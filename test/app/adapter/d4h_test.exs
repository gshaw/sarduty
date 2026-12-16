defmodule App.Adapter.D4HTest do
  use ExUnit.Case, async: true

  alias App.Adapter.D4H

  defp context do
    D4H.build_context(access_key: "key", api_host: "api.team-manager.ca.d4h.com", d4h_team_id: 1)
  end

  describe "the whiteboard (#515)" do
    defp whiteboard_context(api_host),
      do: D4H.build_context(access_key: "key", api_host: api_host, d4h_team_id: 1)

    test "reads every note, the newest first, from D4H and from Records" do
      for host <- ["api.team-manager.ca.d4h.com", D4H.records_host()] do
        Req.Test.stub(App.Adapter.D4H, fn conn ->
          conn = Plug.Conn.fetch_query_params(conn)
          assert conn.request_path == "/v3/team/1/whiteboard"
          assert %{"sort" => "createdAt", "order" => "desc", "size" => "1000"} = conn.query_params

          Req.Test.json(conn, %{
            "results" => [
              %{"id" => 2, "text" => "Live", "owner" => %{"resourceType" => "Team"}},
              %{"id" => 1, "text" => "Old", "owner" => %{"resourceType" => "Organisation"}}
            ],
            "totalSize" => 2
          })
        end)

        context = whiteboard_context(host)

        assert {:ok, [%{text: "Live", owner_kind: :team}, %{owner_kind: :organization}]} =
                 D4H.fetch_whiteboard_notes(context)
      end
    end

    test "a 403 is the module off, and any other failure raises" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn
        |> Plug.Conn.put_status(403)
        |> Req.Test.json(%{"title" => "Forbidden"})
      end)

      context = whiteboard_context("api.team-manager.ca.d4h.com")
      assert D4H.fetch_whiteboard_notes(context) == :off

      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 401, ""))
      assert_raise D4H.Error, fn -> D4H.fetch_whiteboard_notes(context) end
    end
  end

  describe "safety reports (#841)" do
    test "a 403 from any of the three lists is the module off, and any other failure raises" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn |> Plug.Conn.put_status(403) |> Req.Test.json(%{"title" => "Forbidden"})
      end)

      assert D4H.fetch_safety_reports(context()) == :off
      assert D4H.fetch_safety_report_categories(context()) == :off
      assert D4H.fetch_safety_report_severities(context()) == :off

      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 500, ""))
      assert_raise D4H.Error, fn -> D4H.fetch_safety_reports(context()) end
    end

    test "reads the lists from the team's own paths" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        App.SafetyReportStub.answer(conn, %{
          "health-safety-reports" => [App.SafetyReportStub.report(5)],
          "health-safety-categories" => [App.SafetyReportStub.category(1, "Near Miss")],
          "health-safety-severities" => [App.SafetyReportStub.severity(2, "Minor")]
        })
      end)

      assert {:ok, [%D4H.SafetyReport{d4h_safety_report_id: 5}]} =
               D4H.fetch_safety_reports(context())

      assert {:ok, [%{d4h_category_id: 1, title: "Near Miss"}]} =
               D4H.fetch_safety_report_categories(context())

      assert {:ok, [%{d4h_severity_id: 2, title: "Minor", score: 2}]} =
               D4H.fetch_safety_report_severities(context())
    end

    # A 200 that isn't a page may be the rows themselves, and its error reaches the log
    # and Honeybadger, so it must not carry a report's words.
    test "an answer that isn't a page raises without its words" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        Req.Test.json(conn, [%{"id" => 1, "description" => "Broke my wrist on the ridge"}])
      end)

      for read <- [
            fn -> D4H.fetch_safety_reports(context()) end,
            fn -> D4H.fetch_list_head(context(), "/health-safety-reports") end
          ] do
        error = assert_raise D4H.Error, read
        refute Exception.message(error) =~ "wrist"
        refute Exception.message(error) =~ "ridge"
        assert Exception.message(error) =~ "/health-safety-reports"
      end
    end

    test "a change with no pin sends 0,0 to D4H and null to Records (#1160)" do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:patch, conn.host, Jason.decode!(body)})
        Req.Test.json(conn, App.SafetyReportStub.report(5))
      end)

      attrs = %{"place" => nil, "location" => nil}

      for host <- ["api.team-manager.ca.d4h.com", D4H.records_host()] do
        context = D4H.build_context(access_key: "key", api_host: host, d4h_team_id: 1)
        assert {:ok, _report} = D4H.update_safety_report(context, 5, attrs)
      end

      assert_received {:patch, "api.team-manager.ca.d4h.com",
                       %{"location" => %{"lat" => 0, "lng" => 0}}}

      assert_received {:patch, _records, %{"location" => nil, "address" => %{"street" => ""}}}
    end

    test "a change with a bad pin leaves the pin alone (#1160)" do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:patch, Jason.decode!(body)})
        Req.Test.json(conn, App.SafetyReportStub.report(5))
      end)

      context =
        D4H.build_context(
          access_key: "key",
          api_host: "api.team-manager.ca.d4h.com",
          d4h_team_id: 1
        )

      assert {:ok, _report} = D4H.update_safety_report(context, 5, %{"location" => "nowhere"})

      assert_received {:patch, body}
      refute Map.has_key?(body, "location")
    end

    test "a 0,0 pin reads as none" do
      read = fn coordinates ->
        location = %{"type" => "Point", "coordinates" => coordinates}
        report = App.SafetyReportStub.report(5, %{"location" => location})
        D4H.SafetyReport.build(report).coordinate
      end

      assert read.([0, 0]) == nil
      assert read.([-123.0371, 49.3652]) == {49.3652, -123.0371}
    end
  end

  describe "fetch_whoami (#537)" do
    defp whoami, do: fetch_whoami([])

    defp fetch_whoami(opts),
      do: D4H.fetch_whoami([access_key: "key", api_host: "api.team-manager.ca.d4h.com"] ++ opts)

    test "a 401, a 403, or no team is a refused key" do
      for status <- [401, 403] do
        Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, status, ""))
        assert whoami() == {:error, :refused}
      end

      Req.Test.stub(App.Adapter.D4H, &Req.Test.json(&1, %{"members" => []}))
      assert whoami() == {:error, :refused}
    end

    # #727: the account whoami has no rights, so a check that read only it saw none.
    test "the key's rights come from the team's whoami, and Records sends none" do
      member = %{
        "id" => 70,
        "name" => "SAR Duty",
        "owner" => %{"resourceType" => "Team", "id" => 7}
      }

      rights = %{"Team" => %{"READ" => true}}

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        case conn.request_path do
          "/v3/whoami" -> Req.Test.json(conn, %{"account" => %{}, "members" => [member]})
          "/v3/team/7/whoami" -> Req.Test.json(conn, %{"context" => %{"permissions" => rights}})
        end
      end)

      assert {:ok, %{permissions: ^rights}} = whoami()
      assert {:ok, %{permissions: ^rights}} = fetch_whoami(d4h_team_id: 7)
      assert {:ok, %{permissions: nil}} = fetch_whoami(d4h_team_id: 8)

      records = D4H.fetch_whoami(access_key: "key", api_host: D4H.records_host())
      assert {:ok, %{permissions: nil}} = records
    end

    test "an outage is D4H not answering, not a bad key" do
      for status <- [500, 503] do
        Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, status, ""))
        assert whoami() == {:error, :unreachable}
      end

      Req.Test.stub(App.Adapter.D4H, &Req.Test.transport_error(&1, :timeout))
      assert whoami() == {:error, :unreachable}
    end
  end

  test "reads the team's own field values, and PATCHes only them (#1056)" do
    values = [%{"customField" => %{"id" => 701}, "value" => "604-555-0101"}]
    test = self()

    Req.Test.stub(App.Adapter.D4H, fn conn ->
      assert conn.request_path == "/v3/team/1/teams/1"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {conn.method, body})

      Req.Test.json(conn, %{
        "id" => 1,
        "title" => "Coast Range SAR",
        "customFieldValues" => values
      })
    end)

    assert {:ok, %D4H.Team{custom_values: %{"701" => "604-555-0101"}}} =
             D4H.fetch_team(context())

    assert {:ok, %D4H.Team{d4h_team_id: 1}} =
             D4H.update_team(context(), %{"custom_values" => %{"701" => "604-555-0101"}})

    assert_received {"PATCH", body}

    assert Jason.decode!(body) == %{
             "customFieldValues" => [%{"id" => 701, "value" => "604-555-0101"}]
           }
  end

  test "a team with no profile image has no logo to fetch" do
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      assert conn.request_path == "/v3/team/1/documents"
      Req.Test.json(conn, %{"results" => []})
    end)

    assert D4H.fetch_team_image(context()) == :none
  end

  test "downloads the team's profile image" do
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      case conn.request_path do
        "/v3/team/1/documents" -> Req.Test.json(conn, %{"results" => [%{"id" => 7}]})
        "/v3/team/1/documents/7/download" -> Plug.Conn.send_resp(conn, 200, "png bytes")
      end
    end)

    assert D4H.fetch_team_image(context()) == {:ok, "png bytes", "team.png"}
  end

  test "lists award certificates, and downloads one with its type" do
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)

      case conn.request_path do
        "/v3/team/1/documents" ->
          assert conn.query_params["target_resource_type"] == "MemberQualificationAward"

          Req.Test.json(conn, %{
            "results" => [%{"id" => 7, "targetResource" => %{"id" => 55}}],
            "totalSize" => 1
          })

        "/v3/team/1/documents/7/download" ->
          conn
          |> Plug.Conn.put_resp_content_type("application/pdf", nil)
          |> Plug.Conn.send_resp(200, "%PDF")
      end
    end)

    assert [%{d4h_document_id: 7, d4h_target_id: 55}] = D4H.fetch_award_documents(context())
    assert D4H.fetch_document(context(), 7) == {:ok, "%PDF", "application/pdf"}
  end

  describe "what an equipment batch adds (#1224)" do
    defp batch_stub(answer) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        path = String.replace_prefix(conn.request_path, "/v3/team/1", "")
        if body != "", do: send(test, {conn.method, path, Jason.decode!(body)})
        Req.Test.json(conn, answer)
      end)
    end

    test "reads the groups, with whose each is" do
      batch_stub(%{
        "results" => [
          %{"id" => 1, "title" => "Storage", "owner" => %{"resourceType" => "Team"}},
          %{"id" => 2, "title" => "Vehicles", "owner" => %{"resourceType" => "Organisation"}}
        ],
        "totalSize" => 2
      })

      assert [
               %{d4h_group_id: 1, title: "Storage", organization_owned: false},
               %{d4h_group_id: 2, organization_owned: true}
             ] = D4H.fetch_equipment_groups(context())
    end

    test "adds a group, a category in one, and an item with how many it is" do
      batch_stub(%{"id" => 9, "title" => "Storage", "results" => [], "totalSize" => 0})
      assert {:ok, 9} = D4H.create_equipment_group(context(), "Storage")
      assert_received {"POST", "/equipment-categories", %{"title" => "Storage"}}

      assert {:ok, %{d4h_kind_id: 9}} =
               D4H.create_equipment_kind_in(context(), 9, "Case", "equipment")

      assert_received {"POST", "/equipment-kinds",
                       %{"title" => "Case", "type" => "EQUIPMENT", "categoryId" => 9}}

      assert {:ok, 9} = D4H.create_equipment_place(context(), "Annex")
      assert_received {"POST", "/equipment-locations", %{"title" => "Annex"}}

      attrs = %{"title" => "AA batteries", "quantity" => 24, "d4h_kind_id" => 3}
      assert {:ok, _item} = D4H.create_equipment_item(context(), attrs)

      assert_received {"POST", "/equipment",
                       %{"ref" => "AA batteries", "quantity" => 24, "kindId" => 3}}
    end
  end

  test "uploads a certificate to an award, seen only by the team's admins" do
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      assert {conn.method, conn.request_path} == {"POST", "/v3/team/1/documents"}
      conn = Plug.Parsers.call(conn, Plug.Parsers.init(parsers: [:multipart]))

      assert %{
               "title" => "First Aid certificate",
               "targetResourceType" => "MemberQualificationAward",
               "targetResourceId" => "55",
               "restricted" => "RESTRICTED",
               "file" => %Plug.Upload{filename: "first-aid.pdf", content_type: "application/pdf"}
             } = conn.body_params

      Req.Test.json(conn, %{"id" => 9, "targetResource" => %{"id" => 55}})
    end)

    file = %{
      title: "First Aid certificate",
      bytes: "%PDF",
      filename: "first-aid.pdf",
      content_type: "application/pdf"
    }

    assert {:ok, %{d4h_document_id: 9, d4h_target_id: 55}} =
             D4H.upload_document(context(), 55, file)
  end

  describe "a member's photo (#1028)" do
    defp photo_context(api_host),
      do: D4H.build_context(access_key: "key", api_host: api_host, d4h_team_id: 1)

    # Any host that is not a D4H region speaks Records' API: SAR Duty Records, and the
    # throwaway one the Records repo's bin/check-sarduty runs this adapter against.
    test "a Records team still PUTs the image" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        assert {conn.method, conn.request_path} == {"PUT", "/v3/team/1/members/70/image"}
        assert {:ok, "jpeg bytes", conn} = Plug.Conn.read_body(conn)
        Req.Test.json(conn, App.RecordsStub.member_json(70))
      end)

      for host <- [D4H.records_host(), "local"] do
        assert {:ok, %D4H.Member{d4h_member_id: 70}} =
                 host |> photo_context() |> D4H.set_member_photo(70, "jpeg bytes")
      end
    end

    test "a refusal comes back as the error" do
      Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, 403, ""))

      assert {:error, %D4H.Error{status: 403}} =
               "api.ca.d4h.org" |> photo_context() |> D4H.set_member_photo(70, "jpeg bytes")
    end
  end

  test "reads one member's awards" do
    Req.Test.stub(App.Adapter.D4H, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      assert conn.request_path == "/v3/team/1/member-qualification-awards"
      assert conn.query_params["member_id"] == "7"

      Req.Test.json(conn, %{
        "results" => [
          %{
            "id" => 3,
            "member" => %{"resourceType" => "Member", "id" => 7},
            "qualification" => %{"id" => 4},
            "startsAt" => "2026-10-01T07:00:00.000Z",
            "endsAt" => nil
          }
        ],
        "totalSize" => 1
      })
    end)

    assert [%{d4h_award_id: 3, d4h_member_id: 7, d4h_qualification_id: 4}] =
             D4H.fetch_member_awards(context(), 7)
  end

  describe "services" do
    test "a team is on Records only at Records' host" do
      assert D4H.service(%App.Model.Team{d4h_api_host: "records.sarduty.com"}) == :records
      assert D4H.service(%App.Model.Team{d4h_api_host: "api.team-manager.ca.d4h.com"}) == :d4h
      assert D4H.records?("records.sarduty.com")
      refute D4H.records?("api.team-manager.us.d4h.com")
    end

    test "the approved list is every D4H region, then Records" do
      hosts = D4H.service_hosts()
      assert List.last(hosts) == "records.sarduty.com"
      assert D4H.regions() |> Map.values() |> Enum.all?(&(&1 in hosts))
      assert length(hosts) == map_size(D4H.regions()) + 1
    end

    test "the words people read name the service" do
      assert D4H.service_name(:records) == "SAR Duty Records"
      assert D4H.key_name("records.sarduty.com") == "Records access key"
      assert D4H.key_name("api.team-manager.ca.d4h.com") == "D4H access key"
    end

    test "an error names who refused or did not answer" do
      refused = %D4H.Error{status: 403, message: "Forbidden (403)"}
      assert D4H.error_text(:d4h, refused) == "D4H refused it: Forbidden (403)"

      down = %D4H.Error{status: 503, message: "Service Unavailable (503)"}
      assert D4H.error_text(:records, down) == "SAR Duty Records did not answer. Try again."

      timeout = %Req.TransportError{reason: :timeout}
      assert D4H.error_text(:d4h, timeout) == "D4H did not answer. Try again."
    end

    test "every team unpublishes in SAR Duty" do
      assert D4H.unpublish_text(:d4h) == "Unpublish it with Change activity first."
      refute D4H.unpublish_text(:d4h) =~ "D4H"
      refute D4H.unpublish_text(:records) =~ "Records"
    end
  end

  describe "one activity and its attendance (#33)" do
    defp refuse(conn, status, title),
      do: conn |> Plug.Conn.put_status(status) |> Req.Test.json(%{"title" => title})

    test "fetches an activity" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        assert conn.request_path == "/v3/team/1/exercises/7"

        Req.Test.json(conn, %{
          "id" => 7,
          "owner" => %{"resourceType" => "Team", "id" => 1},
          "startsAt" => "2026-10-01T18:00:00Z",
          "endsAt" => "2026-10-01T21:00:00Z",
          "tags" => []
        })
      end)

      assert {:ok, %D4H.Activity{d4h_activity_id: 7}} =
               D4H.fetch_activity(context(), 7, "exercise")
    end

    test "an activity D4H has not got, or a refused key, is an error" do
      for {status, title} <- [{404, "Not Found"}, {401, "Unauthorized"}],
          kind <- ["event", "incident", "exercise"] do
        Req.Test.stub(App.Adapter.D4H, &refuse(&1, status, title))

        assert {:error, %D4H.Error{status: ^status} = error} =
                 D4H.fetch_activity(context(), 7, kind)

        assert Exception.message(error) == "#{title} (#{status})"
      end
    end

    test "fetches an activity's attendance" do
      Req.Test.stub(App.Adapter.D4H, &Req.Test.json(&1, %{"results" => [], "totalSize" => 0}))

      assert D4H.fetch_activity_attendance(context(), 7, []) == {:ok, []}
    end

    test "attendance D4H has not got, or a refused key, is an error" do
      for {status, title} <- [{404, "Not Found"}, {401, "Unauthorized"}] do
        Req.Test.stub(App.Adapter.D4H, &refuse(&1, status, title))

        assert {:error, %D4H.Error{status: ^status}} =
                 D4H.fetch_activity_attendance(context(), 7, [])
      end
    end
  end

  describe "lists" do
    # Tags on `page` of a list of `total`, 1000 to a page, numbered from 0.
    defp tag_page(conn, total, short_by \\ 0) do
      conn = Plug.Conn.fetch_query_params(conn)
      page = String.to_integer(conn.query_params["page"])
      first = page * 1000
      last = min(first + 1000, total - short_by) - 1
      results = for id <- first..last//1, do: %{"id" => id, "title" => "Tag #{id}"}
      Req.Test.json(conn, %{"results" => results, "totalSize" => total})
    end

    test "fetches every page and keeps them in order" do
      Req.Test.stub(App.Adapter.D4H, &tag_page(&1, 4500))

      tags = D4H.fetch_tags(context())

      assert length(tags) == 4500
      assert Enum.map(tags, & &1.d4h_tag_id) == Enum.to_list(0..4499)
    end

    test "raises when D4H returns fewer rows than its total" do
      Req.Test.stub(App.Adapter.D4H, &tag_page(&1, 2500, 600))

      assert_raise D4H.Error, ~r/1900 of 2500/, fn -> D4H.fetch_tags(context()) end
    end

    test "an error on a later page raises with D4H's status" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)

        if conn.query_params["page"] == "2",
          do: conn |> Plug.Conn.put_status(403) |> Req.Test.json(%{"title" => "Forbidden"}),
          else: tag_page(conn, 3500)
      end)

      error = assert_raise D4H.Error, fn -> D4H.fetch_tags(context()) end
      assert error.status == 403
    end

    test "a list's head is its total and newest change" do
      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        assert conn.query_params["sort"] == "updatedAt"
        assert conn.query_params["order"] == "desc"
        assert conn.query_params["size"] == "1"

        Req.Test.json(conn, %{
          "results" => [%{"id" => 1, "updatedAt" => "2026-10-05T12:00:00.123Z"}],
          "totalSize" => 189
        })
      end)

      assert D4H.fetch_list_head(context(), "/members") ==
               %{total_size: 189, newest_updated_at: ~U[2026-10-05 12:00:00.123Z]}
    end

    test "changed attendance stops at the first row older than the cursor" do
      row = fn id, updated_at ->
        %{
          "id" => id,
          "activity" => %{"resourceType" => "Event", "id" => 9},
          "member" => %{"resourceType" => "Member", "id" => 1},
          "startsAt" => "2026-10-01T10:00:00Z",
          "endsAt" => "2026-10-01T12:00:00Z",
          "duration" => 120,
          "status" => "ATTENDING",
          "updatedAt" => updated_at
        }
      end

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        assert conn.query_params["page"] == "0"

        Req.Test.json(conn, %{
          "results" => [
            row.(3, "2026-10-06T09:00:00Z"),
            row.(2, "2026-10-06T08:00:00Z"),
            row.(1, "2026-10-01T08:00:00Z")
          ],
          "totalSize" => 3000
        })
      end)

      rows = D4H.fetch_attendances_changed_since(context(), ~U[2026-10-06 07:55:00Z])
      assert Enum.map(rows, & &1.d4h_attendance_id) == [3, 2]
    end
  end

  describe "a member's photo on D4H (#1028)" do
    defp d4h_context,
      do:
        D4H.build_context(
          access_key: "key",
          api_host: "api.team-manager.ca.d4h.com",
          d4h_team_id: 1
        )

    # Each request goes to the test as {method, path, query, body}. The list of profile
    # documents answers `old_ids`, and `reply` answers every write.
    defp stub_documents(old_ids, reply) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {conn.method, conn.request_path, conn.query_params, body})

        case conn.method do
          "GET" ->
            results = Enum.map(old_ids, &%{"id" => &1})
            Req.Test.json(conn, %{"results" => results, "totalSize" => length(results)})

          method ->
            {status, json} = reply.(method)
            conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
        end
      end)
    end

    test "a new photo is a profile document, and the old ones go once it is in" do
      stub_documents([11, 12], fn _method -> {200, %{"id" => 99}} end)

      assert {:ok, %D4H.Document{d4h_document_id: 99}} =
               D4H.set_member_photo(d4h_context(), 70, "jpeg bytes")

      assert_received {"GET", "/v3/team/1/documents", query, ""}

      assert query == %{
               "target_resource_type" => "Member",
               "target_resource_id" => "70",
               "profile" => "true"
             }

      assert_received {"POST", "/v3/team/1/documents", _query, form}
      assert form =~ ~s(name="targetResourceType"\r\n\r\nMember)
      assert form =~ ~s(name="targetResourceId"\r\n\r\n70)
      assert form =~ ~s(name="profile"\r\n\r\ntrue)
      assert form =~ "jpeg bytes"

      assert_received {"DELETE", "/v3/team/1/documents/11", _query, _body}
      assert_received {"DELETE", "/v3/team/1/documents/12", _query, _body}
    end

    test "a refused photo deletes nothing, so the old one stays" do
      stub_documents([11], fn _method -> {403, %{"title" => "Forbidden"}} end)

      assert {:error, %D4H.Error{status: 403}} =
               D4H.set_member_photo(d4h_context(), 70, "jpeg bytes")

      refute_received {"DELETE", _path, _query, _body}
    end

    test "removing deletes every profile document" do
      stub_documents([11, 12], fn _method -> {200, %{}} end)

      assert {:ok, 70} = D4H.remove_member_photo(d4h_context(), 70)
      assert_received {"DELETE", "/v3/team/1/documents/11", _query, _body}
      assert_received {"DELETE", "/v3/team/1/documents/12", _query, _body}
    end

    test "a refused remove stops at the first refusal and says so" do
      stub_documents([11, 12], fn _method -> {403, %{"title" => "Forbidden"}} end)

      assert {:error, %D4H.Error{status: 403}} = D4H.remove_member_photo(d4h_context(), 70)
      assert_received {"DELETE", "/v3/team/1/documents/11", _query, _body}
      refute_received {"DELETE", "/v3/team/1/documents/12", _query, _body}
    end
  end

  describe "a team's own custom fields (#1056)" do
    # Answers every write with `reply` and sends the test what came.
    defp stub_write(status \\ 200, reply) do
      test = self()

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {conn.method, conn.request_path, body != "" && Jason.decode!(body)})
        conn |> Plug.Conn.put_status(status) |> Req.Test.json(reply)
      end)
    end

    defp field_json(attrs) do
      Map.merge(
        %{
          "id" => 93,
          "targetResourceType" => "Incident",
          "title" => "Debrief held",
          "type" => "SINGLE_CHOICE",
          "restricted" => "UNRESTRICTED",
          "memberPrivacy" => "HIDDEN",
          "mandatory" => false,
          "ordering" => 3,
          "bundle" => %{"id" => 5},
          "owner" => %{"resourceType" => "Team", "id" => 1},
          "options" => [%{"id" => 43, "label" => "Yes", "ordering" => 0, "archivedAt" => nil}]
        },
        attrs
      )
    end

    test "adds a field in D4H's words, and answers with it" do
      stub_write(field_json(%{}))

      assert {:ok, %D4H.CustomField{d4h_custom_field_id: 93, d4h_bundle_id: 5, options: [yes]}} =
               D4H.create_custom_field(context(), %{
                 "target" => "incident",
                 "title" => "Debrief held",
                 "field_type" => "single_choice",
                 "options" => ["Yes", "No"],
                 "hint" => "Held within 48 hours",
                 "required" => true,
                 "restricted" => false,
                 "member_privacy" => "hidden",
                 "value_units" => nil,
                 "ordering" => 3,
                 "d4h_bundle_id" => 5,
                 "archived" => false,
                 "created_in_set" => true
               })

      assert yes["label"] == "Yes"
      assert_received {"POST", "/v3/team/1/custom-fields", body}

      assert body == %{
               "targetResourceType" => "Incident",
               "title" => "Debrief held",
               "type" => "SINGLE_CHOICE",
               "options" => [
                 %{"label" => "Yes", "ordering" => 0},
                 %{"label" => "No", "ordering" => 1}
               ],
               "hint" => "Held within 48 hours",
               "mandatory" => true,
               "restricted" => "UNRESTRICTED",
               "memberPrivacy" => "HIDDEN",
               "valueUnits" => nil,
               "ordering" => 3,
               "resourceBundleId" => 5,
               "archived" => false
             }
    end

    test "a change sends only what it names, never the kind, type, or choices" do
      stub_write(field_json(%{"title" => "Debrief"}))

      assert {:ok, %D4H.CustomField{title: "Debrief"}} =
               D4H.update_custom_field(context(), 93, %{
                 "title" => "Debrief",
                 "restricted" => true,
                 "member_privacy" => "editable",
                 "target" => "member",
                 "field_type" => "text",
                 "options" => ["A"]
               })

      assert_received {"PATCH", "/v3/team/1/custom-fields/93", body}

      assert body == %{
               "title" => "Debrief",
               "restricted" => "RESTRICTED",
               "memberPrivacy" => "EDITABLE"
             }
    end

    test "deletes a field, and one already gone counts as deleted" do
      for status <- [204, 404] do
        Req.Test.stub(App.Adapter.D4H, &Plug.Conn.send_resp(&1, status, ""))
        assert D4H.delete_custom_field(context(), 93) == {:ok, 93}
      end

      stub_write(409, %{"title" => "Records hold answers to it"})
      assert {:error, %D4H.Error{status: 409}} = D4H.delete_custom_field(context(), 93)
    end

    test "adds, renames, and archives a choice" do
      option = %{"id" => 44, "label" => "No", "ordering" => 1, "archivedAt" => nil}
      stub_write(option)

      assert {:ok, %{"id" => 44, "label" => "No", "archived" => false}} =
               D4H.create_custom_field_option(context(), 93, %{
                 "label" => "No",
                 "ordering" => 1,
                 "d4h_custom_field_id" => 93
               })

      assert_received {"POST", "/v3/team/1/custom-field-options", body}
      assert body == %{"customFieldId" => 93, "label" => "No", "ordering" => 1}

      stub_write(%{option | "archivedAt" => "2026-11-13T00:00:00Z"})

      assert {:ok, %{"archived" => true}} =
               D4H.update_custom_field_option(context(), 44, %{
                 "archived" => true,
                 "d4h_custom_field_id" => 93
               })

      assert_received {"PATCH", "/v3/team/1/custom-field-options/44", %{"archived" => true}}
    end

    test "adds a bundle for one kind's fields" do
      stub_write(%{
        "id" => 6,
        "title" => "Debrief",
        "ordering" => 1,
        "target" => %{"resourceType" => "CustomField", "subResourceType" => "Incident"},
        "owner" => %{"resourceType" => "Team", "id" => 1}
      })

      assert {:ok, %D4H.ResourceBundle{d4h_bundle_id: 6, target: "incident"}} =
               D4H.create_resource_bundle(context(), "incident", "Debrief", 1)

      assert_received {"POST", "/v3/team/1/resource-bundles", body}

      assert body == %{
               "title" => "Debrief",
               "targetResourceType" => "CustomField",
               "targetSubResourceType" => "Incident",
               "ordering" => 1
             }
    end
  end

  describe "an item's brand and model on Records (#1142)" do
    defp brands_stub do
      test = self()
      {:ok, store} = Agent.start_link(fn -> %{brands: [{7, "Motorola"}], models: []} end)

      Req.Test.stub(App.Adapter.D4H, fn conn ->
        conn = Plug.Conn.fetch_query_params(conn)
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        path = String.replace(conn.request_path, ~r{^/v3/team/\d+}, "")
        json = if body == "", do: nil, else: Jason.decode!(body)
        send(test, {conn.method, path, conn.query_params, json})
        Req.Test.json(conn, brands_reply(store, conn.method, path, conn.query_params, json))
      end)
    end

    defp brands_reply(store, "GET", "/equipment-brands", _params, _json) do
      brands = Agent.get(store, & &1.brands)
      page(for {id, title} <- brands, do: %{"id" => id, "title" => title})
    end

    defp brands_reply(store, "GET", "/equipment-models", %{"brand_id" => brand_id}, _json) do
      brand_id = String.to_integer(brand_id)
      models = Agent.get(store, & &1.models)
      page(for {id, b, title} <- models, b == brand_id, do: %{"id" => id, "title" => title})
    end

    defp brands_reply(store, "POST", "/equipment-models", _params, json) do
      Agent.update(store, &%{&1 | models: [{9, json["brandId"], json["title"]} | &1.models]})
      Map.put(json, "id", 9)
    end

    defp brands_reply(_store, "PATCH", "/equipment/" <> id, _params, _json),
      do: %{"id" => String.to_integer(id), "ref" => "Radio 1"}

    defp page(results), do: %{"results" => results, "totalSize" => length(results)}

    defp records_context,
      do: D4H.build_context(access_key: "key", api_host: D4H.records_host(), d4h_team_id: 1)

    test "finds the brand ignoring case, adds a missing model under it, and sends both ids" do
      brands_stub()
      attrs = %{"brand" => "motorola", "model" => "APX 900"}

      assert {:ok, _item} = D4H.update_equipment_item(records_context(), 50, attrs)

      refute_received {"POST", "/equipment-brands", _params, _json}
      assert_received {"GET", "/equipment-brands", %{"title" => "motorola"}, _json}

      assert_received {"GET", "/equipment-models", %{"brand_id" => "7", "title" => "APX 900"},
                       _json}

      assert_received {"POST", "/equipment-models", _params,
                       %{"title" => "APX 900", "brandId" => 7}}

      assert_received {"PATCH", "/equipment/50", _params, %{"brandId" => 7, "modelId" => 9}}

      assert {:ok, _item} = D4H.update_equipment_item(records_context(), 50, attrs)
      refute_received {"POST", _path, _params, _json}
      assert_received {"PATCH", "/equipment/50", _params, %{"brandId" => 7, "modelId" => 9}}
    end

    test "a lookup Records doesn't answer is an error, not a crash" do
      Req.Test.stub(App.Adapter.D4H, &Req.Test.transport_error(&1, :timeout))
      attrs = %{"brand" => "Motorola", "model" => "APX 900"}

      assert {:error, %D4H.Error{}} = D4H.update_equipment_item(records_context(), 50, attrs)
    end

    test "blanks send null for both" do
      brands_stub()

      assert {:ok, _item} =
               D4H.update_equipment_item(records_context(), 50, %{"brand" => nil, "model" => nil})

      assert_received {"PATCH", "/equipment/50", _params, %{"brandId" => nil, "modelId" => nil}}
      refute_received {"GET", _path, _params, _json}
    end
  end
end

defmodule Web.MemberPagesTest do
  # Every page a member reaches, opened as a member and as a team admin viewing as one
  # (#440). Each link to a team page opens for them, and each event a member's control
  # sends reaches the page, so a button never does nothing. Viewing as a member, a
  # control that saves is refused with a message instead (Web.ViewAsControllerTest). The
  # rules are in docs/members.md, "Opening a page to members".
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures, only: [draft_fixture: 5, place_fixture: 3, prepared_photo: 0]
  import Phoenix.LiveViewTest

  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Operation.StartEquipmentBatch
  alias App.Repo

  setup %{conn: conn} do
    %{team: team, member: sam, user: sam_user} = member_with_login_fixture(%{name: "Sam Rivera"})

    team =
      team
      |> Ecto.Changeset.change(
        id_cards_enabled: true,
        certificates_enabled: true,
        member_photos_enabled: true,
        safety_reports_enabled: true,
        files_enabled: true,
        checklists_enabled: true,
        equipment_batches_enabled: true
      )
      |> Repo.update!()

    admin = App.AccountsFixtures.user_fixture()
    manager_fixture(team, %{email: admin.email, name: "Alex Chen"})

    avery = member_fixture(team, %{name: "Avery Chen"})
    group_member_fixture(group_fixture(team, %{title: "Callout"}), avery)
    certificate_award_fixture(team, avery)
    away_period_fixture(avery, Date.add(Date.utc_today(), -5), Date.add(Date.utc_today(), 30))
    # An item with a model and a file on each (#1184 Part 3), on an activity, so the
    # Equipment tab links it.
    item =
      equipment_item_fixture(team, %{
        member_id: avery.id,
        brand: "Ford",
        d4h_brand_id: 71,
        model: "F-550",
        d4h_model_id: 77,
        kind: "Truck",
        d4h_kind_id: 901,
        notes: "Spare key in the hall."
      })

    model =
      Repo.insert!(%App.Model.EquipmentModel{team_id: team.id, d4h_model_id: 77, title: "F-550"})

    # Its brand, category, and a place with an item in it (#1250), which members browse.
    brand =
      Repo.insert!(%App.Model.EquipmentBrand{team_id: team.id, d4h_brand_id: 71, title: "Ford"})

    category =
      Repo.insert!(%App.Model.EquipmentKind{
        team_id: team.id,
        d4h_kind_id: 901,
        d4h_category_id: 90,
        title: "Truck",
        item_type: "vehicle"
      })

    hall =
      Repo.insert!(%App.Model.EquipmentPlace{
        team_id: team.id,
        d4h_location_id: 501,
        title: "Hall"
      })

    equipment_item_fixture(team, %{
      title: "Spare truck",
      location_title: "Hall",
      d4h_location_id: 501,
      brand: "Ford",
      d4h_brand_id: 71,
      kind: "Truck",
      d4h_kind_id: 901
    })

    item_file = record_file_fixture(item, %{member_id: sam.id})
    checklist = checklist_fixture(team, %{name: "Weekly truck check", items: [item]})

    check =
      check_fixture(item, checklist, sam, %{
        answers: %{"Tires: pressure and tread" => {:problem, "Rear left tire low"}}
      })

    model_file = record_file_fixture(model, %{name: "Manual.png", member_id: sam.id})

    now = DateTime.utc_now() |> DateTime.truncate(:second)
    past = activity_fixture(team, %{started_at: DateTime.add(now, -3, :day)})
    coming = activity_fixture(team, %{started_at: DateTime.add(now, 3, :day)})

    # Two on now, so Take attendance lists them rather than opening one's scanner.
    [on_now, _other] =
      for _ <- 1..2,
          do: activity_fixture(team, %{started_at: now, finished_at: DateTime.add(now, 2, :hour)})

    for member <- [sam, avery] do
      attendance_fixture(past, member, %{
        status: "attending",
        started_at: past.started_at,
        finished_at: DateTime.add(past.started_at, 2, :hour)
      })
    end

    attendance_fixture(coming, sam, %{status: "requested"})
    # A file of their own on an activity they attended (#1184), so its page offers Delete.
    file = record_file_fixture(past, %{member_id: sam.id})
    equipment_usage_fixture(past, item)
    whiteboard_note_fixture(team)
    chore = chore_fixture(sam, chore_category_fixture(team))
    tax_credit_letter_fixture(sam)
    certificate = certificate_fixture(sam, qualification_fixture(team))
    # A photo of their own that waits (#1029), so Your membership shows it.
    member_photo_fixture(sam)

    report =
      safety_report_fixture(team, %{
        status: :waiting,
        d4h_safety_report_id: nil,
        member_id: sam.id
      })

    # A request to sign that ended (#993), so its page shows without printing.
    form = form_fixture(organization_fixture([team]), %{state: :on})

    Repo.insert!(%App.Model.SignRequest{
      team_id: team.id,
      activity_id: past.id,
      form_id: form.id,
      member_id: sam.id,
      title: "Task report 26-00001",
      asked_at: DateTime.add(now, -1, :day),
      ended_at: now,
      ended_why: :cancelled
    })

    # A batch that puts what's in a truck into the team's copy (#1224), which Sam is in.
    {batch, case_draft} = batch(team, admin, sam, sam_user)

    viewing_as =
      build_conn()
      |> log_in_user(admin)
      |> post(~p"/teams/#{team}/members/#{sam}/view-as")
      |> recycle()

    s = team.subdomain

    pages = [
      "/teams/#{s}",
      "/teams/#{s}/activities",
      "/teams/#{s}/activities/calendar",
      "/teams/#{s}/activities/#{past.id}",
      "/teams/#{s}/activities/#{past.id}/members",
      "/teams/#{s}/activities/#{past.id}/equipment",
      "/teams/#{s}/activities/#{past.id}/fields",
      "/teams/#{s}/activities/#{past.id}/files",
      "/teams/#{s}/activities/#{past.id}/files/#{file.id}",
      "/teams/#{s}/activities/#{past.id}/forms/#{form.id}/sign",
      "/teams/#{s}/equipment",
      "/teams/#{s}/equipment/places/#{hall.id}",
      "/teams/#{s}/equipment/brands/#{brand.id}",
      "/teams/#{s}/equipment/categories/#{category.id}",
      "/teams/#{s}/equipment/#{item.id}",
      "/teams/#{s}/equipment/#{item.id}/fields",
      "/teams/#{s}/equipment/#{item.id}/files",
      "/teams/#{s}/equipment/#{item.id}/files/#{item_file.id}",
      "/teams/#{s}/equipment/models/#{model.id}",
      "/teams/#{s}/equipment/models/#{model.id}/files",
      "/teams/#{s}/equipment/models/#{model.id}/files/#{model_file.id}",
      "/teams/#{s}/equipment/#{item.id}/checks",
      "/teams/#{s}/equipment/#{item.id}/checks/new",
      "/teams/#{s}/equipment/#{item.id}/checks/#{check.id}",
      "/teams/#{s}/checks",
      "/teams/#{s}/equipment/batches/#{batch.id}",
      "/teams/#{s}/equipment/batches/#{batch.id}/existing/#{batch_item(team).id}",
      "/teams/#{s}/equipment/batches/#{batch.id}/items/new?in=draft-#{case_draft.id}",
      "/teams/#{s}/equipment/batches/#{batch.id}/items/#{case_draft.id}",
      "/teams/#{s}/equipment/batches/#{batch.id}/items/#{case_draft.id}/edit",
      "/teams/#{s}/equipment/batches/#{batch.id}/scan",
      "/teams/#{s}/equipment/batches/#{batch.id}/scan-more?like=#{case_draft.id}",
      "/teams/#{s}/activities/#{coming.id}",
      "/teams/#{s}/activities/#{coming.id}/members",
      "/teams/#{s}/take-attendance",
      "/teams/#{s}/activities/#{on_now.id}/take-attendance",
      "/teams/#{s}/members",
      "/teams/#{s}/members/#{avery.id}",
      "/teams/#{s}/members/#{avery.id}/qualifications",
      "/teams/#{s}/members/#{avery.id}/groups",
      "/teams/#{s}/members/#{avery.id}/chores",
      "/teams/#{s}/members/#{avery.id}/equipment",
      "/teams/#{s}/milestones",
      "/teams/#{s}/chores",
      "/teams/#{s}/chores/new",
      "/teams/#{s}/chores/#{chore.id}/edit",
      "/teams/#{s}/safety-reports",
      "/teams/#{s}/safety-reports/new",
      "/teams/#{s}/safety-reports/#{report.id}",
      "/teams/#{s}/safety-reports/#{report.id}/edit",
      "/teams/#{s}/whiteboard",
      "/teams/#{s}/me/photo",
      "/teams/#{s}/help",
      "/teams/#{s}/me",
      "/teams/#{s}/me/activities",
      "/teams/#{s}/certificates/new",
      "/teams/#{s}/certificates/#{certificate.id}/edit",
      "/teams/#{s}/me/mobile",
      "/teams/#{s}/me/address",
      "/teams/#{s}/me/emergency-contacts",
      "/teams/#{s}/me/fields"
    ]

    %{
      member: log_in_user(conn, sam_user),
      viewing_as: viewing_as,
      pages: pages,
      team: team,
      chore: chore
    }
  end

  defp batch(team, admin, sam, sam_user) do
    hall = place_fixture(team, 70, "Hall")

    equipment_item_fixture(team, %{
      title: "Trailer",
      d4h_location_id: 70,
      location_title: hall.title
    })

    now = DateTime.utc_now()
    who = %{user: admin, member: nil, team_admin?: true, viewing_as: nil}
    params = %{"name" => "Trailer", "start" => "place:70"}
    {:ok, batch} = StartEquipmentBatch.call(team, who, params, [sam.id], now)
    who = %{user: sam_user, member: %{sam | team: team}, team_admin?: false, viewing_as: nil}
    draft = draft_fixture(team, who, batch, :start, "Radio case")

    {:ok, _photo} =
      SaveEquipmentBatchPhoto.add(
        team,
        who,
        batch.id,
        draft.id,
        prepared_photo(),
        now
      )

    {batch, draft}
  end

  defp batch_item(team),
    do: Repo.get_by!(App.Model.EquipmentItem, team_id: team.id, title: "Trailer")

  # The Members tab's steps (#895) are its own LiveView's routes, but offer a member
  # nothing: they land on the tab. Web.ActivityMembersLiveTest opens one as a member.
  # An item's History is its LiveView's route, but 404s for a member (#1184 Part 3);
  # Web.EquipmentFilesLiveTest opens it as one.
  @not_swept [
    "/teams/:subdomain/equipment/:id/history",
    "/teams/:subdomain/activities/:id/members/ask",
    "/teams/:subdomain/activities/:id/members/remove",
    "/teams/:subdomain/activities/:id/members/update"
  ]

  test "the sweep opens every LiveView a member reaches", %{pages: pages} do
    swept = MapSet.new(pages, &route(&1).route)

    live_views =
      for path <- Web.RouterTest.member_route_paths(),
          path not in @not_swept,
          %{metadata: %{phoenix_live_view: _}} <- [route_template(path)],
          into: MapSet.new(),
          do: path

    assert swept == live_views
  end

  for who <- [:member, :viewing_as] do
    test "as #{who}: every team link opens for a member", context do
      conn = Map.fetch!(context, unquote(who))
      found = for path <- context.pages, href <- links(conn, path), do: {path, href}

      for {path, href} <- found do
        assert reachable?(href), "#{path} links to #{href}, which a member can't open"
      end

      # The side navigation alone has 6 on every page, so few means the sweep saw nothing.
      assert length(found) > 100
    end
  end

  test "every control's event on a member's page reaches the page", %{member: conn} = context do
    for path <- context.pages do
      view = route(path).view

      for event <- conn |> document(path) |> events() do
        assert Web.UserAuth.page_access(view) == :member or
                 event in Web.UserAuth.view_events(view) or
                 event in Web.UserAuth.member_events(view),
               "#{path} offers #{inspect(event)}, which #{inspect(view)} refuses a member"
      end
    end
  end

  # A form's change only redraws it, so view as gets it too, without the refusal on
  # every keystroke. Take attendance's name box picks on change, a member action.
  test "viewing as a member, every form's change reaches the page",
       %{viewing_as: conn} = context do
    for path <- context.pages do
      view = route(path).view

      for event <- conn |> document(path) |> events(["phx-change"]) do
        assert event in Web.UserAuth.view_events(view) or
                 event in Web.UserAuth.member_events(view),
               "#{path} offers #{inspect(event)}, which #{inspect(view)} refuses view as"
      end
    end
  end

  defp document(conn, path) do
    {:ok, lv, _html} = live(conn, path)
    lv |> render() |> LazyHTML.from_fragment()
  end

  # Links to team pages; the banner's Stop viewing is the team admin's, and a link with
  # a method is a form post.
  defp links(conn, path) do
    for attrs <- conn |> document(path) |> attributes("a[href]"),
        href = attrs["href"],
        String.starts_with?(href, "/teams/"),
        attrs["data-method"] == nil,
        do: href |> URI.parse() |> Map.fetch!(:path)
  end

  # Events the page's handle_event gets: a control's own event, or a JS command's push,
  # unless it targets a component, which handles it and checks for itself.
  defp events(doc, names \\ ["phx-click", "phx-submit", "phx-change"]) do
    for attrs <- attributes(doc, Enum.map_join(names, ", ", &"[#{&1}]")),
        attrs["phx-target"] == nil,
        name <- names,
        value = attrs[name],
        event <- event_names(value),
        not String.starts_with?(event, "lv:"),
        uniq: true,
        do: event
  end

  defp event_names(nil), do: []

  defp event_names("[" <> _ = js) do
    for ["push", %{"event" => event} = args] <- Jason.decode!(js),
        args["target"] == nil,
        do: event
  end

  defp event_names(event), do: [event]

  defp attributes(doc, selector),
    do: doc |> LazyHTML.query(selector) |> LazyHTML.attributes() |> Enum.map(&Map.new/1)

  defp reachable?(path) do
    case route(path) do
      %{route: route} -> route in Web.RouterTest.member_route_paths()
      _none -> false
    end
  end

  defp route(path) do
    %{path: path} = URI.parse(path)

    case Phoenix.Router.route_info(Web.Router, "GET", path, "www.example.com") do
      %{phoenix_live_view: {view, _action, _opts, _extra}} = info -> Map.put(info, :view, view)
      :error -> nil
      info -> info
    end
  end

  defp route_template(path), do: Enum.find(Web.Router.__routes__(), &(&1.path == path))
end

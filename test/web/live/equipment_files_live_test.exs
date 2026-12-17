defmodule Web.EquipmentFilesLiveTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentModel
  alias App.Model.RecordFile
  alias App.Operation.AddFiles
  alias App.Repo

  # An equipment item's files (#1184 Part 3): its own and its model's on its Files tab,
  # a file's page under any item of the model, the item's photo, Add files with who the
  # files are for, and the item's page as a member sees it.
  setup %{conn: conn} do
    team = member_logins_team_fixture(%{name: "Coast Range SAR", files_enabled: true})
    admin = user_fixture()
    manager_fixture(team, %{email: admin.email, name: "Alex Chen"})
    cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
    f550 = Repo.insert!(%EquipmentModel{team_id: team.id, d4h_model_id: 55, title: "F-550"})
    truck = fn title -> item(team, title, %{brand: "Ford", model: "F-550", d4h_model_id: 55}) end

    %{
      team: team,
      cam: cam,
      f550: f550,
      truck1: truck.("Truck 1"),
      truck2: truck.("Truck 2"),
      radio: item(team, "Radio 1", %{}),
      admin_user: admin,
      admin: log_in_user(conn, admin),
      as_cam: log_in_user(conn, user_fixture(%{email: cam.email}))
    }
  end

  defp item(team, title, attrs),
    do: equipment_item_fixture(team, Map.merge(%{title: title, location_title: "Hall"}, attrs))

  defp tab(team, item, query \\ ""), do: ~p"/teams/#{team}/equipment/#{item.id}/files" <> query
  defp page(team, item, file), do: ~p"/teams/#{team}/equipment/#{item.id}/files/#{file.id}"

  defp route(team, item, file),
    do: ~p"/teams/#{team}/equipment/#{item.id}/files/#{file.id}/file"

  defp at(minutes), do: DateTime.add(~U[2026-12-02 03:00:00.000000Z], minutes, :minute)

  defp file(record, minutes, attrs \\ %{}),
    do:
      record_file_fixture(
        record,
        Map.merge(%{inserted_at: at(minutes), name: "IMG_#{minutes}.jpeg"}, attrs)
      )

  defp pdf(record, minutes, name),
    do: file(record, minutes, %{bytes: pdf_fixture(), name: name})

  defp text(lv, selector),
    do:
      lv
      |> element(selector)
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.text()
      |> String.trim()

  describe "an item's Files tab" do
    test "holds its own files and its model's, with For, and no other item's", ctx do
      registration = pdf(ctx.truck1, 1, "Registration.pdf")
      manual = pdf(ctx.f550, 2, "F-550 owner's manual.pdf")
      radio_sheet = pdf(ctx.radio, 3, "Programming.pdf")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.truck1, "?view=list"))
      assert has_element?(lv, "#files-list-#{registration.id}")
      assert has_element?(lv, "#files-list-#{manual.id}")
      refute has_element?(lv, "#files-list-#{radio_sheet.id}")
      assert lv |> element("#files-list-#{registration.id}") |> render() =~ "Truck 1"
      assert lv |> element("#files-list-#{manual.id}") |> render() =~ "Every F-550"
      assert has_element?(lv, "#item-files-tab th", "For")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.truck2))
      assert has_element?(lv, "#files-grid-#{manual.id}")
      refute has_element?(lv, "#files-grid-#{registration.id}")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.radio))
      assert has_element?(lv, "#files-grid-#{radio_sheet.id}")
      refute has_element?(lv, "#files-grid-#{manual.id}")
    end

    test "sits after Fields and before History, sorts by For, and is gone with Files off",
         ctx do
      pdf(ctx.truck1, 1, "Registration.pdf")
      pdf(ctx.f550, 2, "Manual.pdf")

      {:ok, lv, html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      [tabs] = html |> Floki.parse_document!() |> Floki.find("nav[aria-label='Item']")
      labels = tabs |> Floki.find("a") |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
      assert labels == ["Activities", "Files", "History"]
      refute has_element?(lv, "a", "Add files")

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.truck1, "?view=list&sort=for"))

      names =
        lv
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("#files-list a.link")
        |> Enum.map(&Floki.text/1)

      assert Enum.map(names, &String.trim/1) == ["Manual.pdf", "Registration.pdf"]

      ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()
      assert_raise Web.Status.NotFound, fn -> live(ctx.admin, tab(ctx.team, ctx.truck1)) end
      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      refute has_element?(lv, "nav[aria-label='Item'] a", "Files")
    end
  end

  describe "a file's page on an item" do
    test "a model's file opens under every item of the model and no other", ctx do
      manual = pdf(ctx.f550, 1, "Manual.pdf")

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, ctx.truck2, manual))
      assert text(lv, "#file-on-label") == "Model"
      assert text(lv, "#file-on") == "Ford F-550"
      model = ~p"/teams/#{ctx.team}/equipment/models/#{ctx.f550.id}"
      assert has_element?(lv, ~s|a#file-on[href="#{model}"]|)

      assert lv |> element("#file-delete") |> render() =~
               "Delete Manual.pdf? All 2 F-550 items lose it. It is gone for good."

      assert_raise Ecto.NoResultsError, fn ->
        live(ctx.admin, page(ctx.team, ctx.radio, manual))
      end

      assert_error_sent 404, fn -> get(ctx.admin, route(ctx.team, ctx.radio, manual)) end
      assert ctx.admin |> get(route(ctx.team, ctx.truck1, manual)) |> response(200)

      lv |> element("#file-delete") |> render_click()
      assert_redirect(lv, tab(ctx.team, ctx.truck2))
      assert Repo.get(RecordFile, manual.id) == nil
      assert manual |> record_file_bytes() |> Enum.all?(&(&1 == {:error, :not_found}))
    end

    test "an item's own file names the item, which opens it, and steps through both", ctx do
      registration = pdf(ctx.truck1, 1, "Registration.pdf")
      manual = pdf(ctx.f550, 2, "Manual.pdf")

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, ctx.truck1, registration))

      assert has_element?(
               lv,
               ~s|a#file-on[href="/teams/#{ctx.team.subdomain}/equipment/#{ctx.truck1.id}"]|
             )

      assert text(lv, "#file-on-label") == "Item"
      assert text(lv, "#file-position") == "2 of 2"
      assert has_element?(lv, ~s|#file-previous[href="#{page(ctx.team, ctx.truck1, manual)}"]|)

      assert lv |> element("#file-delete") |> render() =~
               "Delete Registration.pdf? It is gone for good."
    end

    test "Rename file changes a model's file on every item, and its download", ctx do
      manual = pdf(ctx.f550, 1, "f550-om-2019-en.pdf")
      {:ok, other, _html} = live(ctx.admin, page(ctx.team, ctx.truck1, manual))
      {:ok, tab, _html} = live(ctx.admin, tab(ctx.team, ctx.truck1))
      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, ctx.truck2, manual))

      lv |> element("#file-rename") |> render_click()
      render_hook(lv, "rename", %{"name" => "F-550 manual"})
      assert has_element?(lv, "h1", "F-550 manual.pdf")

      render(other)
      assert has_element?(other, "h1", "F-550 manual.pdf")
      render(tab)
      assert has_element?(tab, "#files-grid-#{manual.id}", "F-550 manual.pdf")

      conn = get(ctx.admin, route(ctx.team, ctx.truck2, manual) <> "?download=1")

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="F-550 manual.pdf")
             ]
    end

    test "a member renames none, on an item or its model", ctx do
      file = pdf(ctx.truck1, 1, "Registration.pdf")
      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, ctx.truck1, file))
      refute has_element?(lv, "#file-rename")
      render_hook(lv, "ask-rename", %{})
      render_hook(lv, "rename", %{"name" => "Mine"})
      assert Repo.reload!(file).name == "Registration.pdf"
    end

    test "deleting a model of one item says so" do
      assert Web.DeleteConfirm.file(%RecordFile{name: "M.pdf"}, {"F-550", 1})["data-confirm"] ==
               "Delete M.pdf? The 1 F-550 item loses it. It is gone for good."
    end
  end

  describe "deletes say the files go (#1184 R46)" do
    test "an item's confirm counts its own files, not its model's", ctx do
      pdf(ctx.f550, 1, "Manual.pdf")
      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")

      assert lv |> element("#item-delete") |> render() =~
               "Delete Truck 1? Its activities lose it too. To keep its history, retire it instead."

      for n <- 2..4, do: pdf(ctx.truck1, n, "Doc #{n}.pdf")
      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")

      assert lv |> element("#item-delete") |> render() =~
               "Delete Truck 1? Its activities lose it too, and its 3 files are deleted. To keep its history, retire it instead."
    end

    test "a model's confirm counts its files" do
      model = %EquipmentModel{title: "APX 6000"}
      assert Web.DeleteConfirm.model(model)["data-confirm"] == "Delete APX 6000?"

      assert Web.DeleteConfirm.model(model, 2)["data-confirm"] ==
               "Delete APX 6000? Its 2 files are deleted too."
    end
  end

  describe "deleting many on an item" do
    test "the confirm says every item of the model loses its files, and both go", ctx do
      own = file(ctx.truck1, 1)
      shared = file(ctx.f550, 2)
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.truck1, "?view=list"))
      form = element(lv, "#files-list-form")
      dialog = "dialog[data-confirm-event=delete_checked]"

      render_change(form, %{"file_ids" => ["#{shared.id}"]})
      render_submit(form)
      assert text(lv, "#{dialog} [data-part=warning]") == "Every Ford F-550 item loses it."
      lv |> element(dialog) |> render_hook("cancel_delete")

      render_change(form, %{"file_ids" => ["#{own.id}", "#{shared.id}"]})
      render_submit(form)
      assert text(lv, "#{dialog} [data-part=warning]") == "Every Ford F-550 item loses 1 of them."
      assert has_element?(lv, "#{dialog} .btn-danger", "Delete 2 files")

      lv |> element(dialog) |> render_hook("delete_checked")
      assert has_element?(lv, "#flash-info", "Deleted 2 files.")
      refute Repo.get(RecordFile, own.id)
      refute Repo.get(RecordFile, shared.id)
    end
  end

  describe "the item's photo" do
    test "is its first-added photo every member sees, then its model's, then none", ctx do
      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      refute has_element?(lv, "#item-photo")

      model_photo = file(ctx.f550, 1)
      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      assert has_element?(lv, ~s|#item-photo[href="#{page(ctx.team, ctx.truck1, model_photo)}"]|)

      file(ctx.truck1, 2, %{admins_only: true})
      pdf(ctx.truck1, 3, "Doc.pdf")
      first = file(ctx.truck1, 4)
      file(ctx.truck1, 5)
      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      assert has_element?(lv, ~s|#item-photo[href="#{page(ctx.team, ctx.truck1, first)}"]|)

      ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()
      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      refute has_element?(lv, "#item-photo")

      App.Model.Team
      |> Repo.get!(ctx.team.id)
      |> Ecto.Changeset.change(files_enabled: true)
      |> Repo.update!()

      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      assert has_element?(lv, "#item-photo")
    end
  end

  describe "Add files on an item" do
    defp upload(lv, name, bytes, type) do
      input =
        file_input(lv, "#files-add-form", :files, [%{name: name, content: bytes, type: type}])

      render_upload(input, name)
      settle(lv)
    end

    # Each file goes in under App.TaskSupervisor, and the page hears once it's in.
    defp settle(lv) do
      for pid <- Task.Supervisor.children(App.TaskSupervisor) do
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 5000
      end

      render(lv)
      lv
    end

    test "is green on the tab, and asks who the files are for only on an item with a model",
         ctx do
      truck3 = item(ctx.team, "Truck 4", %{brand: "Ford", model: "F-550", d4h_model_id: 55})
      {:ok, lv, html} = live(ctx.admin, tab(ctx.team, ctx.truck1))

      assert has_element?(lv, "#files-actions #files-add.btn-success", "Add files")
      assert Web.MainButtons.problems(html) == []
      assert has_element?(lv, "#files-admins-only")
      assert has_element?(lv, "#files-actions #files-for-choices legend", "These files are for")
      assert has_element?(lv, "#files-for[value=item][checked]")
      assert render(lv) =~ "This item only, such as its programming sheet or a photo of damage."
      assert render(lv) =~ "Every Ford F-550"
      assert render(lv) =~ "3 items: Truck 1, Truck 2, and Truck 4. For a manual."
      assert has_element?(lv, "#files-hint", "Up to 20 at a time, 25 MB each.")
      refute has_element?(lv, "#files-hint", "someone the team came to help")
      assert truck3

      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.radio))
      assert has_element?(lv, "#files-add")
      refute has_element?(lv, "#files-for-choices")
    end

    test "for the model keeps one file, which shows on every item of it, open ones too", ctx do
      {:ok, other, _html} = live(ctx.admin, tab(ctx.team, ctx.truck2))
      {:ok, radio, _html} = live(ctx.admin, tab(ctx.team, ctx.radio))
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.truck1))
      lv |> form("#files-add-form", %{"for" => "model"}) |> render_change()
      upload(lv, "Manual.pdf", pdf_fixture(), "application/pdf")

      [file] = Repo.all(RecordFile)
      assert file.equipment_model_id == ctx.f550.id
      assert file.equipment_item_id == nil
      assert has_element?(lv, "#files-grid-#{file.id}", "Manual.pdf")

      render(other)
      assert has_element?(other, "#files-grid-#{file.id}")
      refute has_element?(radio, "#files-grid-#{file.id}")
    end

    test "for the item keeps it on the item alone", ctx do
      {:ok, lv, _html} = live(ctx.admin, tab(ctx.team, ctx.truck1))
      upload(lv, "Damage.png", png_fixture(40, 30), "image/png")

      [file] = Repo.all(RecordFile)
      assert file.equipment_item_id == ctx.truck1.id
      assert file.equipment_model_id == nil
    end

    test "a forged model on an item with none adds nothing, and a member adds nothing", ctx do
      path = Path.join(System.tmp_dir!(), "forged-#{System.unique_integer([:positive])}.pdf")
      File.write!(path, pdf_fixture())
      files = [%{path: path, name: "Manual.pdf"}]
      admin = %{user: ctx.admin_user, member: nil, team_admin?: true}

      assert AddFiles.call(ctx.team, {ctx.radio, :model}, admin, files, false) ==
               {:error, :no_model}

      member = %{user: user_fixture(), member: ctx.cam, team_admin?: false}

      assert AddFiles.call(ctx.team, {ctx.truck1, :item}, member, files, false) ==
               {:error, :not_team_admin}

      assert Repo.all(RecordFile) == []

      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.truck1))
      refute has_element?(lv, "#files-add")
      refute has_element?(lv, "#files-add-form")
    end
  end

  describe "a member on an item's page" do
    setup ctx do
      reason =
        Repo.insert!(%App.Model.EquipmentRetiredReason{
          team_id: ctx.team.id,
          d4h_retired_reason_id: 4,
          title: "Damaged"
        })

      truck =
        ctx.truck1
        |> Ecto.Changeset.change(
          notes: "Spare key in the hall.",
          status: "retired",
          d4h_retired_reason_id: reason.d4h_retired_reason_id,
          custom_values: %{"901" => "open", "902" => "secret"}
        )
        |> Repo.update!()

      custom_field_fixture(ctx.team, %{
        d4h_custom_field_id: 901,
        target: "equipment",
        title: "Tyres"
      })

      custom_field_fixture(ctx.team, %{
        d4h_custom_field_id: 902,
        target: "equipment",
        title: "Lockbox",
        restricted: true
      })

      template_fixture(ctx.team, "Callout", [{truck, 60}])
      %{truck1: truck}
    end

    test "sees its notes and retired reason, and no Actions, History, Templates, or kept field",
         ctx do
      {:ok, lv, _html} = live(ctx.as_cam, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      assert has_element?(lv, "#item-notes", "Spare key in the hall.")
      assert has_element?(lv, "#item-retired-reason", "Damaged")
      refute has_element?(lv, "#item-actions")
      refute has_element?(lv, "a", "History")
      refute has_element?(lv, "a", "Callout")
      model = ~p"/teams/#{ctx.team}/equipment/models/#{ctx.f550.id}"
      assert has_element?(lv, ~s|#item-model a[href="#{model}"]|, "F-550")

      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}")
      assert has_element?(lv, "a", "Callout")

      {:ok, lv, _html} =
        live(ctx.as_cam, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}/fields")

      assert has_element?(lv, "#item-fields", "Tyres")
      refute has_element?(lv, "#item-fields", "Lockbox")
      refute has_element?(lv, "#item-fields-change")

      assert_raise Web.Status.NotFound, fn ->
        live(ctx.as_cam, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck1.id}/history")
      end

      assert_error_sent 404, fn -> get(ctx.as_cam, ~p"/teams/#{ctx.team}/equipment") end
    end

    test "has no link to Team settings on Fields when none is filled in", ctx do
      {:ok, lv, _html} =
        live(ctx.as_cam, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck2.id}/fields")

      refute has_element?(lv, "#item-fields-meanings")

      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.truck2.id}/fields")
      assert has_element?(lv, "#item-fields-meanings")
    end

    test "opens its Files tab and a file's page, whose Download sends the file", ctx do
      manual = pdf(ctx.f550, 1, "Manual.pdf")
      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.truck1))
      assert has_element?(lv, "#files-grid-#{manual.id}")
      refute has_element?(lv, "#files-access")

      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, ctx.truck1, manual))
      assert has_element?(lv, "#file-download")
      refute has_element?(lv, "#file-delete")
      refute has_element?(lv, "#file-admins-only")

      conn = get(ctx.as_cam, route(ctx.team, ctx.truck1, manual) <> "?download=1")
      [{:ok, original} | _rest] = record_file_bytes(manual)
      assert response(conn, 200) == original
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
    end

    test "never gets a Team admins only file", ctx do
      hidden =
        ctx.truck1
        |> pdf(1, "Insurance.pdf")
        |> Ecto.Changeset.change(admins_only: true)
        |> Repo.update!()

      {:ok, lv, _html} = live(ctx.as_cam, tab(ctx.team, ctx.truck1))
      refute has_element?(lv, "#files-grid-#{hidden.id}")

      assert_raise Ecto.NoResultsError, fn ->
        live(ctx.as_cam, page(ctx.team, ctx.truck1, hidden))
      end

      assert_error_sent 404, fn -> get(ctx.as_cam, route(ctx.team, ctx.truck1, hidden)) end
    end

    test "finds the item in search, with no All equipment link", ctx do
      for n <- 1..6, do: item(ctx.team, "Truck spare #{n}", %{})

      groups = Web.Search.run(ctx.team, "truck", team_admin?: false, member?: true)
      equipment = Enum.find(groups, &(&1.kind == :equipment))
      assert equipment.hits != []
      refute equipment.more?

      groups = Web.Search.run(ctx.team, "truck", team_admin?: true, member?: false)
      assert Enum.find(groups, &(&1.kind == :equipment)).more?
    end

    test "opens the item from an activity's Equipment tab", ctx do
      activity = activity_fixture(ctx.team)
      equipment_usage_fixture(activity, ctx.truck2)

      {:ok, lv, _html} =
        live(ctx.as_cam, ~p"/teams/#{ctx.team}/activities/#{activity.id}/equipment")

      assert has_element?(
               lv,
               ~s|a[href="/teams/#{ctx.team.subdomain}/equipment/#{ctx.truck2.id}"]|
             )
    end
  end
end

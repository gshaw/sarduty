defmodule Web.EquipmentModelLiveTest do
  use Web.ConnCase

  import App.AccountsFixtures
  import App.DataFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentPlace
  alias App.Model.RecordFile
  alias App.RecordsStub
  alias App.Repo

  # An equipment model's page: its Items and Files tabs, whose files show on every item of
  # it, and its Actions, for a team admin and for a member, who opens it from a link.
  setup %{conn: conn} do
    team =
      member_logins_team_fixture(%{
        name: "Coast Range SAR",
        files_enabled: true,
        d4h_access_key: "d4h_key"
      })

    admin = user_fixture()
    manager_fixture(team, %{email: admin.email, name: "Alex Chen"})
    cam = member_fixture(team, %{name: "Cameron Ruiz", d4h_permission: 2})
    philips = Repo.insert!(%EquipmentBrand{team_id: team.id, d4h_brand_id: 70, title: "Philips"})
    heartstart = model(team, 700, "HeartStart")

    %{
      team: team,
      cam: cam,
      philips: philips,
      heartstart: heartstart,
      aed1: aed(team, "AED 1"),
      aed2: aed(team, "AED 2"),
      radio: equipment_item_fixture(team, %{title: "Radio 1"}),
      admin: log_in_user(conn, admin),
      as_cam: log_in_user(conn, user_fixture(%{email: cam.email}))
    }
  end

  defp model(team, d4h_id, title, attrs \\ %{}) do
    %EquipmentModel{team_id: team.id, d4h_model_id: d4h_id, d4h_brand_id: 70, title: title}
    |> struct!(attrs)
    |> Repo.insert!()
  end

  defp aed(team, title),
    do:
      equipment_item_fixture(team, %{
        title: title,
        location_title: "Hall",
        brand: "Philips",
        d4h_brand_id: 70,
        model: "HeartStart",
        d4h_model_id: 700
      })

  defp page(team, model), do: ~p"/teams/#{team}/equipment/models/#{model.id}"
  defp files_tab(team, model, query \\ ""), do: page(team, model) <> "/files" <> query

  defp file_page(team, model, file),
    do: ~p"/teams/#{team}/equipment/models/#{model.id}/files/#{file.id}"

  defp manual(record, attrs \\ %{}),
    do:
      record_file_fixture(record, Map.merge(%{bytes: pdf_fixture(), name: "dac-hs1.pdf"}, attrs))

  defp upload(lv, name, bytes, type) do
    input =
      file_input(lv, "#files-add-form", :files, [%{name: name, content: bytes, type: type}])

    render_upload(input, name)

    for pid <- Task.Supervisor.children(App.TaskSupervisor) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 5000
    end

    render(lv)
  end

  describe "a team admin" do
    test "opens it from an item, and a manual added there shows on every item (DW1)", ctx do
      {:ok, item, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.aed1.id}")
      {:ok, other, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.aed2.id}/files")
      item |> element("#item-model a", "HeartStart") |> render_click()
      assert_redirect(item, page(ctx.team, ctx.heartstart))

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, ctx.heartstart))
      assert has_element?(lv, ".tabs [aria-current=page]", "Items")
      refute has_element?(lv, "#files-add")
      files = files_tab(ctx.team, ctx.heartstart)
      lv |> element(".tabs a", "Files") |> render_click()
      assert_redirect(lv, files)

      {:ok, lv, html} = live(ctx.admin, files)
      assert has_element?(lv, "h1", ~r/^\s*Philips HeartStart\s*$/)
      assert has_element?(lv, ".tabs [aria-current=page]", "Files")
      refute has_element?(lv, "#model-items")
      assert has_element?(lv, "#model-files-tab[phx-hook=FileDrop][data-many]")
      assert has_element?(lv, "#files-hint .drop-words", "Or drop them anywhere on this page.")
      assert has_element?(lv, "#files-hint", "They show on every item of this model.")
      refute has_element?(lv, "#files-for-choices")
      refute has_element?(lv, "#files-hint", "someone the team came to help")
      assert Web.MainButtons.problems(html) == []

      upload(lv, "dac-hs1.pdf", pdf_fixture(), "application/pdf")
      [file] = Repo.all(RecordFile)
      assert file.equipment_model_id == ctx.heartstart.id
      assert file.equipment_item_id == nil
      assert has_element?(lv, "#files-grid-#{file.id}", "dac-hs1.pdf")

      render(other)
      assert has_element?(other, "#files-grid-#{file.id}", "dac-hs1.pdf")
      {:ok, tab, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.aed1.id}/files")
      assert has_element?(tab, "#files-grid-#{file.id}")
      {:ok, tab, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/#{ctx.radio.id}/files")
      refute has_element?(tab, "#files-grid-#{file.id}")
    end

    test "sees its items without a Model column, its brand, and the first photo every member sees",
         ctx do
      at = fn minutes -> DateTime.add(~U[2026-12-02 03:00:00.000000Z], minutes, :minute) end
      record_file_fixture(ctx.heartstart, %{admins_only: true, inserted_at: at.(1)})
      first = record_file_fixture(ctx.heartstart, %{inserted_at: at.(2)})
      record_file_fixture(ctx.heartstart, %{inserted_at: at.(3)})
      record_file_fixture(ctx.aed1, %{inserted_at: at.(0)})

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, ctx.heartstart))
      photo = file_page(ctx.team, ctx.heartstart, first)

      assert has_element?(
               lv,
               ~s|#model-head #model-photo[href="#{photo}"] img[src*="size=tile"]|
             )

      assert has_element?(lv, "#items-#{ctx.aed1.id}", "Hall")
      assert has_element?(lv, "#items-#{ctx.aed2.id}")
      refute has_element?(lv, "#items-#{ctx.radio.id}")
      refute has_element?(lv, "#items th", "Model")
      refute has_element?(lv, "#items th", "Category")

      brand = ~p"/teams/#{ctx.team}/equipment/brands/#{ctx.philips.id}"
      assert has_element?(lv, ~s|#model-brand a[href="#{brand}"]|, "Philips")
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{brand}"]|, "Philips")
      rename = ~p"/teams/#{ctx.team}/equipment/models/#{ctx.heartstart.id}/edit"
      assert has_element?(lv, ~s|#model-actions #model-rename[href="#{rename}"]|, "Rename model")
      refute has_element?(lv, "#model-delete[data-confirm]")
      lv |> element("#model-delete", "Delete model") |> render_click()
      assert has_element?(lv, "#flash-error", "has 2 items, so it cannot be deleted.")
    end

    test "Where links an item's place, for a team admin and a member (#1250)", ctx do
      hall =
        Repo.insert!(%EquipmentPlace{team_id: ctx.team.id, d4h_location_id: 90, title: "Hall"})

      ctx.aed1 |> Ecto.Changeset.change(d4h_location_id: 90) |> Repo.update!()
      link = ~s|a[href="#{~p"/teams/#{ctx.team}/equipment/places/#{hall.id}"}"]|

      for {path, where} <- [
            {page(ctx.team, ctx.heartstart), "#items-#{ctx.aed1.id}"},
            {~p"/teams/#{ctx.team}/equipment/#{ctx.aed1.id}", "#item-where"}
          ] do
        for conn <- [ctx.admin, ctx.as_cam] do
          {:ok, lv, _html} = live(conn, path)
          assert has_element?(lv, "#{where} #{link}", "Hall")
        end
      end

      {:ok, lv, _html} = live(ctx.admin, ~p"/teams/#{ctx.team}/equipment/places/#{hall.id}")
      assert has_element?(lv, "#items-#{ctx.aed1.id}")
      refute has_element?(lv, "#items #{link}")
    end

    test "its Category is every one its items have, and goes when none has one", ctx do
      trainer = model(ctx.team, 701, "HeartStart Trainer")
      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, trainer))
      refute has_element?(lv, "#model-category")

      for kind <- ["Medical", "AED", "Medical", nil],
          do: equipment_item_fixture(ctx.team, %{d4h_model_id: 701, kind: kind})

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, trainer))
      assert has_element?(lv, "#model-category", "AED, Medical")
      refute has_element?(lv, "#model-category a")
    end

    test "its Category links to the category's page, for a member too (#1250)", ctx do
      aed =
        Repo.insert!(%EquipmentKind{
          team_id: ctx.team.id,
          d4h_kind_id: 900,
          d4h_category_id: 90,
          title: "AED",
          item_type: "equipment"
        })

      ctx.aed1 |> Ecto.Changeset.change(kind: "AED", d4h_kind_id: 900) |> Repo.update!()
      ctx.aed2 |> Ecto.Changeset.change(kind: "Trainer", d4h_kind_id: nil) |> Repo.update!()

      link =
        ~s|#model-category a[href="#{~p"/teams/#{ctx.team}/equipment/categories/#{aed.id}"}"]|

      for conn <- [ctx.admin, ctx.as_cam] do
        {:ok, lv, _html} = live(conn, page(ctx.team, ctx.heartstart))
        assert has_element?(lv, link, "AED")
        assert has_element?(lv, "#model-category", "AED, Trainer")
        refute has_element?(lv, "#model-category a", "Trainer")
      end
    end

    test "a model with no items takes a file first, and Delete goes to the brand", ctx do
      trainer = model(ctx.team, 701, "HeartStart Trainer")
      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, trainer))
      assert has_element?(lv, "#model-items p", "No items have this model.")
      assert lv |> element("#model-delete") |> render() =~ "Delete HeartStart Trainer?"

      {:ok, files, _html} = live(ctx.admin, files_tab(ctx.team, trainer))
      upload(files, "Trainer.pdf", pdf_fixture(), "application/pdf")
      [file] = Repo.all(RecordFile)
      assert lv |> element("#model-delete") |> render() =~ "Its 1 file is deleted too."

      {:ok, opened, _html} = live(ctx.admin, file_page(ctx.team, trainer, file))

      assert has_element?(
               opened,
               "#file-delete[data-confirm='Delete Trainer.pdf? It is gone for good.']"
             )

      RecordsStub.stub(fn "DELETE", "/equipment-models/701", nil -> {200, %{}} end)
      lv |> element("#model-delete") |> render_click()
      flash = assert_redirect(lv, ~p"/teams/#{ctx.team}/equipment/brands/#{ctx.philips.id}")
      assert flash["info"] == "Deleted HeartStart Trainer."
      assert Repo.all(RecordFile) == []
    end

    test "a delete of one an item got since is refused, and the page shows the item", ctx do
      trainer = model(ctx.team, 701, "HeartStart Trainer")
      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, trainer))
      item = equipment_item_fixture(ctx.team, %{title: "Trainer 1", d4h_model_id: 701})

      lv |> element("#model-delete") |> render_click()
      assert has_element?(lv, "#flash-error", "has 1 item, so it cannot be deleted.")
      assert has_element?(lv, "#items-#{item.id}")
      refute has_element?(lv, "#model-delete[data-confirm]")
    end

    test "a model the organization owns takes files, and has no Actions", ctx do
      owned = model(ctx.team, 702, "FRx", %{organization_owned: true})
      {:ok, lv, _html} = live(ctx.admin, files_tab(ctx.team, owned))
      assert has_element?(lv, "#files-add")
      refute has_element?(lv, "#model-actions")
    end

    test "deleting checked files says every item loses them", ctx do
      file = manual(ctx.heartstart)
      {:ok, lv, _html} = live(ctx.admin, files_tab(ctx.team, ctx.heartstart, "?view=list"))
      refute has_element?(lv, "#files-list th", "For")
      lv |> form("#files-list-form", %{"file_ids" => ["#{file.id}"]}) |> render_change()
      lv |> form("#files-list-form") |> render_submit()
      assert has_element?(lv, "dialog", "Every Philips HeartStart item loses it.")
    end

    test "with Files off, has only its Items tab, and its Actions", ctx do
      file = manual(ctx.heartstart)
      ctx.team |> Ecto.Changeset.change(files_enabled: false) |> Repo.update!()

      {:ok, lv, _html} = live(ctx.admin, page(ctx.team, ctx.heartstart))
      assert has_element?(lv, "#items-#{ctx.aed1.id}")
      assert has_element?(lv, "#model-actions")
      assert has_element?(lv, ".tabs [aria-current=page]", "Items")
      refute has_element?(lv, ".tabs a", "Files")

      assert_raise Web.Status.NotFound, fn ->
        live(ctx.admin, files_tab(ctx.team, ctx.heartstart))
      end

      assert_raise Web.Status.NotFound, fn ->
        live(ctx.admin, file_page(ctx.team, ctx.heartstart, file))
      end

      assert_error_sent 404, fn ->
        get(ctx.admin, file_page(ctx.team, ctx.heartstart, file) <> "/file")
      end
    end
  end

  describe "a file under the model" do
    test "steps through the model's files, and goes back to its Files tab", ctx do
      old = manual(ctx.heartstart, %{inserted_at: ~U[2026-12-01 03:00:00.000000Z]})
      new = record_file_fixture(ctx.heartstart, %{inserted_at: ~U[2026-12-02 03:00:00.000000Z]})
      own = manual(ctx.aed1, %{name: "Registration.pdf"})
      back = files_tab(ctx.team, ctx.heartstart)

      {:ok, lv, _html} = live(ctx.admin, file_page(ctx.team, ctx.heartstart, new))
      assert has_element?(lv, "#file-position", "1 of 2")
      assert has_element?(lv, ~s|#file-next[href="#{file_page(ctx.team, ctx.heartstart, old)}"]|)
      model = page(ctx.team, ctx.heartstart)
      assert has_element?(lv, "#file-on-label", "Model")
      assert has_element?(lv, ~s|#file-on[href="#{model}"]|, "Philips HeartStart")
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{model}"]|, "HeartStart")
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{back}"]|, "Files")
      assert lv |> element("#file-delete") |> render() =~ "All 2 HeartStart items lose it."

      lv |> element("#file-delete") |> render_click()
      assert_redirect(lv, back)

      assert_raise Ecto.NoResultsError, fn ->
        live(ctx.admin, file_page(ctx.team, ctx.heartstart, own))
      end

      assert_error_sent 404, fn ->
        get(ctx.admin, file_page(ctx.team, ctx.heartstart, own) <> "/file")
      end
    end

    test "Rename file changes it on the model's Files tab and its download", ctx do
      file = manual(ctx.heartstart)
      {:ok, list, _html} = live(ctx.admin, files_tab(ctx.team, ctx.heartstart))
      {:ok, lv, _html} = live(ctx.admin, file_page(ctx.team, ctx.heartstart, file))
      lv |> element("#file-rename", "Rename file") |> render_click()
      assert has_element?(lv, "#file-name[value='dac-hs1']")
      render_hook(lv, "rename", %{"name" => "HeartStart manual"})
      assert has_element?(lv, "h1", "HeartStart manual.pdf")

      render(list)
      assert has_element?(list, "#files-grid-#{file.id}", "HeartStart manual.pdf")

      conn =
        get(ctx.admin, file_page(ctx.team, ctx.heartstart, file) <> "/file?download=1")

      assert get_resp_header(conn, "content-disposition") == [
               ~s(attachment; filename="HeartStart manual.pdf")
             ]
    end
  end

  describe "a member (DW2)" do
    test "opens it and its manual from a link, with no Add files and no Actions", ctx do
      manual = manual(ctx.heartstart)
      hidden = manual(ctx.heartstart, %{name: "Codes.pdf", admins_only: true})

      {:ok, lv, _html} = live(ctx.as_cam, page(ctx.team, ctx.heartstart))
      assert has_element?(lv, "#items-#{ctx.aed1.id}")
      refute has_element?(lv, "#model-actions")
      brand = ~p"/teams/#{ctx.team}/equipment/brands/#{ctx.philips.id}"
      assert has_element?(lv, ~s|#model-brand a[href="#{brand}"]|, "Philips")
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{~p"/teams/#{ctx.team}/equipment"}"]|)
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{brand}"]|, "Philips")
      refute has_element?(lv, ".breadcrumbs", "Equipment settings")
      render_hook(lv, "delete", %{})
      assert Repo.reload(ctx.heartstart)

      {:ok, lv, _html} = live(ctx.as_cam, files_tab(ctx.team, ctx.heartstart))
      assert has_element?(lv, "#files-grid-#{manual.id}")
      refute has_element?(lv, "#files-grid-#{hidden.id}")
      refute render(lv) =~ "Codes.pdf"
      refute has_element?(lv, "#files-add")
      refute has_element?(lv, "#files-access")
      refute has_element?(lv, "#model-actions")

      {:ok, lv, _html} = live(ctx.as_cam, file_page(ctx.team, ctx.heartstart, manual))
      assert has_element?(lv, "#file-download")
      refute has_element?(lv, "#file-rename")
      refute has_element?(lv, "#file-delete")
      back = files_tab(ctx.team, ctx.heartstart)
      assert has_element?(lv, ~s|.breadcrumbs a[href="#{back}"]|, "Files")
      assert has_element?(lv, ".breadcrumbs a", "Philips")
      refute has_element?(lv, ".breadcrumbs", "Equipment settings")

      path = file_page(ctx.team, ctx.heartstart, manual) <> "/file?download=1"
      assert ctx.as_cam |> get(path) |> response(200)

      assert_raise Ecto.NoResultsError, fn ->
        live(ctx.as_cam, file_page(ctx.team, ctx.heartstart, hidden))
      end

      assert_error_sent 404, fn ->
        get(ctx.as_cam, file_page(ctx.team, ctx.heartstart, hidden) <> "/file")
      end
    end
  end
end

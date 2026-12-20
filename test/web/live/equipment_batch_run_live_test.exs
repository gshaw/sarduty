defmodule Web.EquipmentBatchRunLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.Model.EquipmentBatchFlag
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.ReserveLabels
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Repo
  alias App.ViewModel.EquipmentBatchItemFormViewModel

  setup %{conn: conn} do
    context = batch_team_fixture()
    batch = batch_fixture(context)
    add = &draft_fixture(context.team, context.crew, batch, &1, &2)
    radio_case = add.(:start, %{"title" => "Radio case", "category" => "kind:1"})

    radio =
      add.({:draft, radio_case.id}, %{
        "title" => "Radio 5",
        "category" => "kind:1",
        "barcode" => "CR-104",
        "serial" => "APX-43871",
        "brand" => "Motorola",
        "model" => "APX 900",
        "expires_on" => "2031-03-01",
        "notes" => "Cracked"
      })

    base = "/teams/#{context.team.subdomain}/equipment/batches/#{batch.id}"
    path = base <> "/scan-more?like=#{radio.id}&in=draft-#{radio_case.id}"
    conn = log_in_user(conn, context.crew.user)
    {:ok, lv, _html} = live(conn, path)

    Map.merge(context, %{
      conn: conn,
      batch: batch,
      radio_case: radio_case,
      radio: radio,
      base: base,
      path: path,
      lv: lv
    })
  end

  defp scan(lv, codes), do: render_hook(lv, "scanned", %{"codes" => List.wrap(codes)})
  defp drafts, do: EquipmentBatchItem |> Repo.all() |> Enum.sort_by(& &1.id) |> Enum.drop(2)
  defp titles, do: Enum.map(drafts(), & &1.title)

  defp pair(lv, label, serial) do
    scan(lv, label)
    scan(lv, serial)
  end

  test "a label and a serial number save one item each, with one good tone (DW9)", context do
    %{lv: lv, radio_case: radio_case, radio: radio} = context
    assert has_element?(lv, "h1", "Next up is Radio 6")
    assert has_element?(lv, "#run-next", "Motorola APX 900")
    assert has_element?(lv, "#run-step", "Scan the team label")

    scan(lv, "CR-105")
    assert has_element?(lv, "#run-step", "Scan the serial number")
    assert drafts() == []
    # The label is still in view.
    scan(lv, "cr-105")
    assert drafts() == []
    refute_push_event(lv, "scan-sound", %{sound: :ok}, 20)

    scan(lv, "APX-43872")
    assert_push_event(lv, "scan-sound", %{sound: :ok})

    assert [
             %{
               title: "Radio 6",
               barcode: "CR-105",
               serial: "APX-43872",
               brand: "Motorola",
               model: "APX 900",
               d4h_kind_id: 1,
               expires_on: nil,
               notes: nil
             } = saved
           ] = drafts()

    assert saved.parent_id == radio_case.id
    assert saved.run == radio.run
    assert has_element?(lv, "#run-last", "Radio 6 saved · CR-105")
    assert has_element?(lv, "#run-last", "APX-43872")

    scan(lv, "CR-106")
    lv |> element("#skip-serial") |> render_click()
    assert_push_event(lv, "scan-sound", %{sound: :ok})
    assert [_six, %{title: "Radio 7", serial: nil}] = drafts()
    assert has_element?(lv, "h1", "Next up is Radio 8")
    refute_push_event(lv, "scan-sound", %{sound: :ok}, 20)
  end

  test "a label something has stops it, saves nothing, and takes Scan again or Type code", %{
    lv: lv
  } do
    scan(lv, "CR-104")
    assert has_element?(lv, "#run-paused", "This barcode is already in use.")
    assert_push_event(lv, "scan-sound", %{sound: :error})
    # Still in view, and read again, it changes nothing.
    scan(lv, "CR-105")
    assert has_element?(lv, "#run-paused")

    lv |> element("#scan-again") |> render_click()
    assert has_element?(lv, "#run-step", "Scan the team label")

    scan(lv, <<0>>)
    assert has_element?(lv, "#run-paused")
    lv |> element("#type-code") |> render_click()
    lv |> form("#code-form", %{code: "CR-105"}) |> render_submit()
    assert has_element?(lv, "#run-label", "CR-105")
    assert drafts() == []
  end

  test "the label is kept while its serial number is put right", %{lv: lv} do
    scan(lv, "CR-105")
    scan(lv, "APX-43871")
    assert has_element?(lv, "#run-paused", "Radio 5 has this serial number.")
    assert has_element?(lv, "#run-paused", "Label CR-105 is kept.")
    assert drafts() == []
    lv |> element("#scan-again") |> render_click()
    scan(lv, "APX-43872")
    assert [%{barcode: "CR-105", serial: "APX-43872"}] = drafts()
  end

  # A maker's plate above the team's label is read first (#1240).
  test "a label the team printed is the label, whichever is read first", context do
    %{lv: lv, team: team, admin: admin} = context
    sheet = %{"prefix" => "CR-", "first_number" => "105"}
    {:ok, _run} = ReserveLabels.call(team, admin.user, sheet, DateTime.utc_now())

    scan(lv, ["APX-43872", "CR-105"])
    scan(lv, "APX-43900")
    assert has_element?(lv, "#run-label", "APX-43900")
    scan(lv, "CR-106")

    assert [
             %{barcode: "CR-105", serial: "APX-43872"},
             %{barcode: "CR-106", serial: "APX-43900"}
           ] = drafts()

    scan(lv, "APX-43901")
    scan(lv, ["PART-9", "CR-107"])
    assert has_element?(lv, "#run-paused", "Show only the serial number.")
    assert has_element?(lv, "#run-paused", "Label CR-107 is kept.")
    lv |> element("#scan-again") |> render_click()

    scan(lv, "CR-108")
    assert has_element?(lv, "#run-paused", "This is a team label.")
    assert has_element?(lv, "#run-paused", "Label CR-107 is kept.")
    assert length(drafts()) == 2
  end

  test "codes it can't tell apart save nothing, and it asks for the one", %{lv: lv} do
    scan(lv, ["APX-43872", "OWN-1"])
    assert has_element?(lv, "#run-paused", "Show only the team label.")
    refute has_element?(lv, "#run-paused", "is kept")
    lv |> element("#scan-again") |> render_click()

    scan(lv, "OWN-1")
    scan(lv, ["OWN-1", "APX-43872", "PART-9"])
    assert has_element?(lv, "#run-paused", "Show only the serial number.")
    assert has_element?(lv, "#run-paused", "Label OWN-1 is kept.")
    assert drafts() == []
  end

  test "an item from somewhere else can be flagged from here", context do
    %{lv: lv, team: team, base: base, radio_case: radio_case} = context
    equipment_item_fixture(team, %{title: "Radio 2", barcode: "CR-003"})
    scan(lv, "CR-003")
    assert has_element?(lv, "#code-conflict", "Is this Radio 2?")
    lv |> element("#scan-another") |> render_click()
    assert has_element?(lv, "#run-step", "Scan the team label")
    scan(lv, "CR-003")
    lv |> element("#flag-location") |> render_click()
    assert_redirect(lv, base <> "/items/#{radio_case.id}")
    assert [%{code: "CR-003"}] = Repo.all(EquipmentBatchFlag)
    assert drafts() == []
  end

  test "a label taken by another phone since starts the pair again", context do
    %{lv: lv, team: team, crew: crew, batch: batch} = context
    scan(lv, "CR-105")
    draft_fixture(team, crew, batch, :start, %{"title" => "Saw", "barcode" => "CR-105"})
    scan(lv, "APX-43872")
    assert has_element?(lv, "#run-paused")
    assert titles() == ["Saw"]
    lv |> element("#scan-again") |> render_click()
    assert has_element?(lv, "#run-step", "Scan the team label")
  end

  test "Undo takes back your last one, offers its name, and frees its code", context do
    %{lv: lv, conn: conn} = context
    pair(lv, "CR-105", "APX-43872")
    pair(lv, "CR-106", "APX-43900")
    lv |> element("#run-undo") |> render_click()
    assert titles() == ["Radio 6"]
    assert has_element?(lv, "h1", "Next up is Radio 7")
    pair(lv, "CR-106", "APX-43900")
    assert titles() == ["Radio 6", "Radio 7"]

    # Opened again, it goes on from the last one.
    {:ok, again, _html} = live(conn, assert_patch(lv))
    assert has_element?(again, "h1", "Next up is Radio")
  end

  test "Undo leaves one changed since, and someone else's alone", context do
    %{lv: lv, team: team, batch: batch, radio_case: radio_case} = context
    pair(lv, "CR-105", "APX-43872")
    [six] = drafts()
    form = EquipmentBatchItemFormViewModel.from_draft(six)
    priya = crew_fixture(team, "Priya Nair")

    Repo.insert!(%App.Model.EquipmentBatchMember{
      team_id: team.id,
      equipment_batch_id: batch.id,
      member_id: priya.member.id
    })

    {:ok, _changed} =
      SaveEquipmentBatchItem.change(
        team,
        priya,
        batch.id,
        six.id,
        six.version,
        form,
        %{"notes" => "New"},
        DateTime.utc_now()
      )

    lv |> element("#run-undo") |> render_click()
    assert titles() == ["Radio 6"]
    assert has_element?(lv, "#flash-error", "This item changed. Review it before you continue.")

    theirs =
      draft_fixture(team, priya, batch, {:draft, radio_case.id}, %{"title" => "Radio 7"},
        like: six.id
      )

    assert {:error, _reason} =
             ChangeEquipmentBatch.undo(
               team,
               context.crew,
               batch.id,
               theirs.id,
               DateTime.utc_now()
             )

    assert titles() == ["Radio 6", "Radio 7"]
  end

  test "Add photo goes on the last one saved only, and Undo takes it too", %{lv: lv} do
    pair(lv, "CR-105", "APX-43872")
    pair(lv, "CR-106", "APX-43900")

    lv
    |> file_input("#run-photo-form", :photo, [
      %{name: "a.jpg", content: located_jpeg_fixture(40, 30), type: "image/jpeg"}
    ])
    |> render_upload("a.jpg")

    [_six, seven] = drafts()
    assert [%{equipment_batch_item_id: id}] = Repo.all(EquipmentBatchPhoto)
    assert id == seven.id
    assert has_element?(lv, "#run-last-photos", "1 photo")
    lv |> element("#run-undo") |> render_click()
    assert Repo.all(EquipmentBatchPhoto) == []
  end

  test "Change opens the form with the label read, and Stop saves no half pair", context do
    %{lv: lv, base: base, radio_case: radio_case, radio: radio} = context
    scan(lv, "CR-105")
    assert has_element?(lv, ~s(#stop-scanning[href="#{base}/items/#{radio_case.id}"]))
    change = lv |> element("#run-change") |> render()
    assert change =~ "like=#{radio.id}"
    assert change =~ "code=CR-105"
    assert drafts() == []
  end

  test "a row of batteries repeats as 1 each, never the count", context do
    %{team: team, crew: crew, batch: batch, conn: conn, base: base} = context

    batteries =
      draft_fixture(team, crew, batch, :start, %{
        "title" => "AA",
        "category" => "kind:3",
        "quantity" => "24"
      })

    {:ok, lv, _html} = live(conn, base <> "/scan-more?like=#{batteries.id}")
    pair(lv, "CR-105", "S-1")
    assert [_aa, %{title: "AA", quantity: 1}] = drafts()
  end
end

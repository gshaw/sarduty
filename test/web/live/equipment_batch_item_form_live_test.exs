defmodule Web.EquipmentBatchItemFormLiveTest do
  use Web.ConnCase

  import App.DataFixtures
  import App.EquipmentBatchFixtures
  import Phoenix.LiveViewTest

  alias App.FileStoreOff
  alias App.Model.EquipmentBatchFlag
  alias App.Model.EquipmentBatchItem
  alias App.Model.EquipmentBatchPhoto
  alias App.Operation.ChangeEquipmentBatch
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Repo
  alias App.ViewModel.EquipmentBatchItemFormViewModel

  setup %{conn: conn} do
    context = batch_team_fixture()
    batch = batch_fixture(context)
    Map.merge(context, %{conn: log_in_user(conn, context.crew.user), batch: batch})
  end

  defp batch_path(%{team: team, batch: batch}, rest \\ ""),
    do: "/teams/#{team.subdomain}/equipment/batches/#{batch.id}#{rest}"

  defp open(context, rest) do
    {:ok, lv, _html} = live(context.conn, batch_path(context, rest))
    lv
  end

  defp add(context, place \\ :start, params),
    do: draft_fixture(context.team, context.crew, context.batch, place, params)

  defp save(lv, then, form) do
    lv
    |> form("#batch-item-form", form: form)
    |> put_submitter("button[value=#{then}]")
    |> render_submit()
  end

  defp drafts, do: EquipmentBatchItem |> Repo.all() |> Enum.sort_by(& &1.id)
  defp draft(title), do: Repo.get_by!(EquipmentBatchItem, title: title)

  defp photo_input(lv, name \\ :photo, width \\ 40) do
    file_input(lv, "#batch-item-form", name, [
      %{name: "front.jpg", content: located_jpeg_fixture(width, 30), type: "image/jpeg"}
    ])
  end

  defp value(lv, field), do: lv |> element("#form_#{field}") |> render()

  describe "adding" do
    test "the buttons are in R11's order on both ways in, and each goes where it says (DW4)",
         context do
      like = add(context, %{"title" => "Bag 1"})

      for query <- ["", "?like=#{like.id}"] do
        html = context |> open("/items/new" <> query) |> render()

        ids =
          ~r/id="(save-open|save-item|save-more|batch-item-cancel)"/
          |> Regex.scan(html, capture: :all_but_first)
          |> List.flatten()

        assert ids == ~w(save-open save-item save-more batch-item-cancel)
      end

      lv = open(context, "/items/new")
      save(lv, "open", %{title: "Truck 2", category: "kind:2", barcode: "CR-101"})
      truck = draft("Truck 2")
      assert_redirect(lv, batch_path(context, "/items/#{truck.id}"))
      assert %{d4h_kind_id: 2, barcode: "CR-101", parent_id: nil} = truck

      lv = open(context, "/items/new?in=draft-#{truck.id}")
      assert page_title(lv) =~ "Add to Truck 2"
      save(lv, "return", %{title: "L1"})
      assert_redirect(lv, batch_path(context, "/items/#{truck.id}"))
      assert draft("L1").parent_id == truck.id

      lv = open(context, "/items/new?in=draft-#{truck.id}")
      save(lv, "more", %{title: "Radio 5"})
      radio = draft("Radio 5")
      assert_redirect(lv, batch_path(context, "/scan-more?like=#{radio.id}&in=draft-#{truck.id}"))

      lv = open(context, "/items/new?in=draft-#{truck.id}")

      assert has_element?(
               lv,
               ~s(#batch-item-cancel[href="#{batch_path(context, "/items/#{truck.id}")}"])
             )
    end

    test "needs a name, and lets the category wait", context do
      lv = open(context, "/items/new")
      save(lv, "open", %{title: " "})
      assert has_element?(lv, "#batch-item-form .field-error")
      assert drafts() == []
      save(lv, "open", %{title: "Bag"})
      assert %{d4h_kind_id: nil, category_id: nil} = draft("Bag")
    end

    test "another like it keeps its kind and counts on, and clears the rest (DW8)", context do
      helmet =
        add(context, %{
          "title" => "Helmet 09",
          "category" => "kind:1",
          "barcode" => "H-9",
          "serial" => "S-9",
          "brand" => "Petzl",
          "model" => "Strato",
          "expires_on" => "2031-03-01",
          "notes" => "Red"
        })

      lv = open(context, "/items/new?like=#{helmet.id}")

      for {field, text} <- [title: "Helmet 10", brand: "Petzl", model: "Strato"],
          do: assert(value(lv, field) =~ text)

      assert has_element?(lv, ~s(#form_category option[selected][value="kind:1"]))

      for {field, text} <- [barcode: "H-9", serial: "S-9", expires_on: "2031", notes: "Red"],
          do: refute(value(lv, field) =~ text)

      rope = add(context, %{"title" => "Rope"})
      assert context |> open("/items/new?like=#{rope.id}") |> value(:title) =~ ~s(value="Rope")
    end

    test "a supply is counted, with one expiry, where it is (DW11)", context do
      l1 = add(context, %{"title" => "L1"})
      lv = open(context, "/items/new?in=draft-#{l1.id}")
      assert has_element?(lv, "#form_quantity")
      lv |> form("#batch-item-form", form: %{title: "AA", category: "kind:1"}) |> render_change()
      refute has_element?(lv, "#form_quantity")
      lv |> form("#batch-item-form", form: %{category: "kind:3"}) |> render_change()

      for bad <- ["0", "1.5", "-2", "two", ""] do
        save(lv, "return", %{title: "AA batteries", quantity: bad})
        assert has_element?(lv, "#batch-item-form .field-error"), "took #{inspect(bad)}"
      end

      save(lv, "return", %{title: "AA batteries", quantity: "24", barcode: "X-1"})
      assert has_element?(lv, "#batch-item-form .field-error", "has no barcode")
      assert [_l1] = drafts()

      save(lv, "return", %{
        title: "AA batteries",
        quantity: "24",
        barcode: "",
        expires_on: "2031-03-01"
      })

      assert %{quantity: 24, expires_on: ~D[2031-03-01], parent_id: parent} =
               draft("AA batteries")

      assert parent == l1.id

      lv = open(context, "/items/#{draft("AA batteries").id}/edit")
      lv |> form("#batch-item-form", form: %{category: "kind:1"}) |> render_change()
      assert value(lv, :quantity) =~ ~s(value="24")
      lv |> form("#batch-item-form") |> render_submit()
      assert has_element?(lv, "#batch-item-form .field-error", "Only a Supply category")
    end
  end

  describe "a barcode something has (DW7)" do
    test "stops and keeps the form, then flags where it was found", context do
      %{team: team} = context
      sam = member_fixture(team, %{name: "Sam Rivera"})

      radio =
        equipment_item_fixture(team, %{
          title: "Radio 2",
          barcode: "CR-003",
          serial: "APX-1",
          brand: "Motorola",
          model: "APX 900",
          member_id: sam.id,
          d4h_equipment_id: 300
        })

      case_draft = add(context, %{"title" => "Radio case"})
      lv = open(context, "/items/new?in=draft-#{case_draft.id}")

      lv
      |> form("#batch-item-form", form: %{title: "Radio 5", serial: "APX-43871"})
      |> render_change()

      lv |> element("#scan-barcode") |> render_click()
      render_hook(lv, "scanned", %{"code" => " cr-003 "})

      for text <- ["cr-003 belongs to Radio 2", "Sam Rivera", "Radio case", "APX-1", "Motorola"],
          do: assert(has_element?(lv, "#code-conflict", text))

      assert has_element?(
               lv,
               ~s(#code-conflict-item a[href="/teams/#{team.subdomain}/equipment/#{radio.id}"])
             )

      lv |> element("#scan-another") |> render_click()
      refute has_element?(lv, "#code-conflict")
      assert value(lv, :title) =~ "Radio 5"
      assert value(lv, :serial) =~ "APX-43871"

      render_hook(lv, "scanned", %{"code" => "CR-003"})
      lv |> element("#cancel-conflict") |> render_click()
      assert Repo.all(EquipmentBatchFlag) == []
      assert value(lv, :title) =~ "Radio 5"

      save(lv, "open", %{barcode: "CR-003"})
      assert has_element?(lv, "#code-conflict")
      lv |> element("#flag-location") |> render_click()
      assert_redirect(lv, batch_path(context, "/items/#{case_draft.id}"))

      assert [%{title: "Radio 2", code: "CR-003", found_place: found}] =
               Repo.all(EquipmentBatchFlag)

      assert found =~ "Radio case"
      assert [_case] = drafts()
    end

    test "a draft's is named here and not from another batch, with nothing to flag", context do
      saw = add(context, %{"title" => "Saw", "barcode" => "CR-200"})
      other = batch_fixture(context, %{"name" => "Other"})

      draft_fixture(context.team, context.crew, other, :start, %{
        "title" => "Hidden",
        "barcode" => "CR-201"
      })

      lv = open(context, "/items/new")
      lv |> element("#scan-barcode") |> render_click()
      render_hook(lv, "scanned", %{"code" => "CR-200"})

      assert has_element?(
               lv,
               ~s(#code-conflict-draft a[href="#{batch_path(context, "/items/#{saw.id}")}"])
             )

      refute has_element?(lv, "#flag-location")

      lv |> element("#scan-another") |> render_click()
      render_hook(lv, "scanned", %{"code" => "CR-201"})
      assert has_element?(lv, "#code-conflict", "This barcode is already in use.")
      refute render(lv) =~ "Hidden"
      refute has_element?(lv, "#flag-location")
    end

    test "2 items with one code are never picked between", context do
      for id <- [301, 302],
          do:
            equipment_item_fixture(context.team, %{
              title: "Twin #{id}",
              barcode: "TW-1",
              d4h_equipment_id: id
            })

      lv = open(context, "/items/new?code=TW-1")
      assert has_element?(lv, "#code-conflict", "More than 1 item uses this barcode.")
      refute render(lv) =~ "Twin 301"
      refute has_element?(lv, "#flag-location")
    end

    test "a lost or retired item keeps its code, whatever the case or UPC form", context do
      equipment_item_fixture(context.team, %{
        title: "Lost saw",
        barcode: "0012345678905",
        status: "lost"
      })

      equipment_item_fixture(context.team, %{
        title: "Old saw",
        barcode: "Old-1",
        status: "retired"
      })

      for code <- ["012345678905", "OLD-1"] do
        lv = open(context, "/items/new")
        save(lv, "open", %{title: "New saw", barcode: code})
        assert has_element?(lv, "#code-conflict"), "took #{code}"
      end

      assert drafts() == []
    end

    test "a serial number claims nothing", context do
      equipment_item_fixture(context.team, %{title: "Saw", barcode: "B-1", serial: "SAME"})
      lv = open(context, "/items/new")
      lv |> element("#scan-serial") |> render_click()
      render_hook(lv, "scanned", %{"code" => "SAME"})
      assert value(lv, :serial) =~ "SAME"
      save(lv, "open", %{title: "Other saw", barcode: "SAME"})
      assert %{barcode: "SAME", serial: "SAME"} = draft("Other saw")
    end

    test "its own barcode is no conflict when an item is changed", context do
      saw = add(context, %{"title" => "Saw", "barcode" => "CR-200"})
      lv = open(context, "/items/#{saw.id}/edit")
      lv |> form("#batch-item-form", form: %{title: "Chainsaw"}) |> render_submit()
      assert_redirect(lv, batch_path(context, "/items/#{saw.id}"))
      assert Repo.reload!(saw).title == "Chainsaw"
    end
  end

  describe "photos (DW6)" do
    test "2 stay in order, one is retaken, and they save with the item", context do
      lv = open(context, "/items/new")
      lv |> photo_input() |> render_upload("front.jpg")
      lv |> photo_input(:photo, 60) |> render_upload("front.jpg")
      html = render(lv)

      [first, second] =
        ~r/id="photo-(new-\d+)"/ |> Regex.scan(html, capture: :all_but_first) |> List.flatten()

      lv |> element("#retake-#{second}") |> render_click()
      lv |> photo_input(:retake, 80) |> render_upload("front.jpg")
      assert has_element?(lv, "#photo-#{first}")

      save(lv, "open", %{title: "Radio case"})
      case_draft = draft("Radio case")
      photos = EquipmentBatchPhoto |> Repo.all() |> Enum.sort_by(& &1.position)
      assert [%{position: 1}, %{position: 2}] = photos

      assert Enum.all?(
               photos,
               &(&1.equipment_batch_item_id == case_draft.id and &1.state == :ready)
             )

      {:ok, page, _html} = live(context.conn, batch_path(context, "/items/#{case_draft.id}"))

      for photo <- photos,
          do: assert(has_element?(page, ~s(#batch-item img[src*="/photos/#{photo.id}"])))
    end

    test "something that isn't a photo is refused, and Try again is offered", context do
      case_draft = add(context, %{"title" => "Radio case"})
      lv = open(context, "/items/#{case_draft.id}/edit")
      lv |> photo_input() |> render_upload("front.jpg")
      assert [kept] = Repo.all(EquipmentBatchPhoto)

      lv |> element("#retake-#{kept.id}") |> render_click()

      lv
      |> file_input("#batch-item-form", :retake, [
        %{name: "a.jpg", content: "not a photo", type: "image/jpeg"}
      ])
      |> render_upload("a.jpg")

      assert has_element?(lv, "#photo-error label", "Try again")
      assert Repo.all(EquipmentBatchPhoto) == [kept]
      assert has_element?(lv, "#photo-#{kept.id}")
    end

    test "without a file store, there's no camera button", context do
      FileStoreOff.turn_off()
      lv = open(context, "/items/new")
      refute has_element?(lv, "#batch-item-photos")
    end
  end

  describe "changing" do
    test "someone else's change since is kept, and said (AS2)", context do
      %{team: team, crew: crew, batch: batch} = context
      saw = add(context, %{"title" => "Saw"})
      lv = open(context, "/items/#{saw.id}/edit")
      form = EquipmentBatchItemFormViewModel.from_draft(saw)

      {:ok, _saved} =
        SaveEquipmentBatchItem.change(
          team,
          crew,
          batch.id,
          saw.id,
          saw.version,
          form,
          %{"title" => "Chainsaw", "notes" => "Sharp"},
          DateTime.utc_now()
        )

      lv |> form("#batch-item-form", form: %{title: "Pole saw", serial: "S-1"}) |> render_submit()
      assert has_element?(lv, "#batch-item-clashes", "Someone else saved Name as Chainsaw.")
      assert %{title: "Chainsaw", notes: "Sharp", serial: nil} = Repo.reload!(saw)

      lv |> form("#batch-item-form") |> render_submit()
      assert %{title: "Pole saw", notes: "Sharp", serial: "S-1"} = Repo.reload!(saw)
    end

    test "Delete takes the item out, and frees its code (DW19)", context do
      context = Map.merge(context, truck_fixture(context))
      radio = List.last(context.radios)

      ChangeEquipmentBatch.pack(
        context.team,
        context.crew,
        context.batch.id,
        context.radio_case.id,
        true,
        DateTime.utc_now()
      )

      lv = open(context, "/items/#{context.radio_case.id}/edit")
      refute has_element?(lv, "#batch-item-delete")

      assert has_element?(
               lv,
               "#batch-item-has-items",
               "Radio case has items inside. Move or delete them first."
             )

      render_click(lv, "delete", %{})
      assert Repo.reload(context.radio_case)

      lv = open(context, "/items/#{radio.id}/edit")

      assert lv |> element("#batch-item-delete") |> render() =~
               "Delete Radio 8? It comes out of this batch."

      lv |> element("#batch-item-delete") |> render_click()
      assert_redirect(lv, batch_path(context, "/items/#{context.radio_case.id}"))
      refute Repo.reload(radio)
      refute Repo.reload!(context.radio_case).packed

      lv = open(context, "/items/new")
      save(lv, "open", %{title: "Radio 9", barcode: radio.barcode})
      assert draft("Radio 9").barcode == "CR-107"
    end

    test "from the review, it goes back there", context do
      saw = add(context, %{"title" => "Saw"})
      lv = open(context, "/items/#{saw.id}/edit?back=review")
      assert has_element?(lv, ~s(#batch-item-cancel[href="#{batch_path(context, "/review")}"]))
    end

    test "another batch's item doesn't open here", context do
      other = batch_fixture(context, %{"name" => "Other"})
      foreign = draft_fixture(context.team, context.crew, other, :start, "Foreign")
      start = batch_path(context)

      for rest <- [
            "/items/#{foreign.id}",
            "/items/#{foreign.id}/edit",
            "/items/new?in=draft-#{foreign.id}"
          ],
          do:
            assert(
              {:error, {:live_redirect, %{to: ^start}}} =
                live(context.conn, batch_path(context, rest))
            )
    end
  end
end

defmodule App.EquipmentBatchFixtures do
  @moduledoc "An equipment batch (#1224) and its drafts, made the way the pages make them."

  import App.AccountsFixtures
  import App.DataFixtures

  alias App.Model.EquipmentBatch
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentPlace
  alias App.Operation.RunEquipmentBatch
  alias App.Operation.SaveEquipmentBatchItem
  alias App.Operation.SaveEquipmentBatchPhoto
  alias App.Operation.SendEquipmentBatch
  alias App.Operation.StartEquipmentBatch
  alias App.Repo
  alias App.ViewData.EquipmentBatchTree

  @doc """
  A D4H team with batches and member logins on, its team admin, and Cameron, a member in
  the crew, each as `who` an operation takes. The Hall is a place, and Radio, Truck, and
  Batteries are categories.
  """
  def batch_team_fixture(attrs \\ %{}) do
    %{user: user, team: team} = user_with_team_fixture(%{team: attrs})

    team =
      team
      |> Ecto.Changeset.change(
        equipment_batches_enabled: true,
        member_logins: true,
        d4h_access_key: "batch-key"
      )
      |> Repo.update!()

    cameron = crew_fixture(team, "Cameron Ruiz")

    hall = place_fixture(team, 70, "Hall")

    for {id, title, type} <- [
          {1, "Radio", "equipment"},
          {2, "Truck", "vehicle"},
          {3, "Batteries", "supply"}
        ],
        do: kind_fixture(team, id, title, type)

    %{
      team: team,
      user: user,
      admin: %{user: user, member: nil, team_admin?: true, viewing_as: nil},
      crew: cameron,
      hall: hall
    }
  end

  @doc "A member who logs in, as `who` an operation takes."
  def crew_fixture(team, name) do
    member = member_fixture(team, %{name: name, d4h_permission: 2})
    user = user_fixture(%{email: member.email})
    %{user: user, member: %{member | team: team}, team_admin?: false, viewing_as: nil}
  end

  def place_fixture(team, d4h_id, title),
    do: Repo.insert!(%EquipmentPlace{team_id: team.id, d4h_location_id: d4h_id, title: title})

  def kind_fixture(team, d4h_id, title, type, attrs \\ %{}) do
    %EquipmentKind{
      team_id: team.id,
      d4h_kind_id: d4h_id,
      title: title,
      item_type: type,
      d4h_category_id: 9
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  @doc "A batch at the Hall, with the crew in it, unless `params` says."
  def batch_fixture(%{team: team, admin: admin, crew: crew}, params \\ %{}) do
    params = Map.merge(%{"name" => "Truck 2", "start" => "place:70"}, params)

    {:ok, batch} =
      StartEquipmentBatch.call(team, admin, params, [crew.member.id], DateTime.utc_now())

    batch
  end

  @doc "A draft in `place`, added by `who` as a phone adds one."
  def draft_fixture(team, who, batch, place, params, opts \\ []) do
    params = if is_binary(params), do: %{"title" => params}, else: params

    {:ok, draft} =
      SaveEquipmentBatchItem.add_with_photos(
        team,
        who,
        batch.id,
        place,
        params,
        DateTime.utc_now(),
        opts
      )

    draft
  end

  @doc """
  Truck 2 at the Hall, with 2 compartments, a case of 4 radios, and a box of batteries, as
  the mockups have it: 8 items and their places by name.
  """
  def truck_fixture(%{team: team, crew: crew} = context, params \\ %{}) do
    batch = batch_fixture(context, params)
    add = &draft_fixture(team, crew, batch, &1, &2)
    truck = add.(:start, %{"title" => "Truck 2", "category" => "kind:2", "barcode" => "CR-101"})
    inside = {:draft, truck.id}

    l1 =
      add.(inside, %{"title" => "L1 · Front left", "category" => "kind:1", "barcode" => "CR-102"})

    case_params = %{"title" => "Radio case", "category" => "kind:1", "barcode" => "CR-103"}
    radio_case = add.({:draft, l1.id}, case_params)

    radios =
      for {number, code, serial} <- [
            {5, "CR-104", "APX-43871"},
            {6, "CR-105", "APX-43872"},
            {7, "CR-106", "APX-43900"},
            {8, "CR-107", "APX-43903"}
          ] do
        add.({:draft, radio_case.id}, %{
          "title" => "Radio #{number}",
          "category" => "kind:1",
          "barcode" => code,
          "serial" => serial,
          "brand" => "Motorola",
          "model" => "APX 900"
        })
      end

    batteries =
      add.({:draft, l1.id}, %{
        "title" => "AA batteries",
        "category" => "kind:3",
        "quantity" => "24",
        "expires_on" => "2031-03-01"
      })

    %{
      batch: Repo.get!(EquipmentBatch, batch.id),
      truck: truck,
      l1: l1,
      radio_case: radio_case,
      radios: radios,
      batteries: batteries
    }
  end

  @doc "The batch as it is now, as a tree."
  def tree(team, batch),
    do: EquipmentBatchTree.load(team, Repo.get!(EquipmentBatch, batch.id))

  @doc "Sends the batch as it is now, and waits for the send to finish."
  def send_batch(%{team: team, admin: admin}, batch, reviewed \\ []) do
    tree = tree(team, batch)
    version = Keyword.get(reviewed, :version, tree.batch.version)
    print = Keyword.get(reviewed, :fingerprint, EquipmentBatchTree.fingerprint(tree))
    now = DateTime.utc_now()
    result = SendEquipmentBatch.call(team, admin, tree.batch, version, print, now)
    wait_for_send(tree.batch)
    result
  end

  @doc "Waits for whatever is writing the batch to D4H to finish."
  def wait_for_send(batch) do
    with pid when is_pid(pid) <- RunEquipmentBatch.pid(batch) do
      monitor = Process.monitor(pid)

      receive do: ({:DOWN, ^monitor, :process, ^pid, _reason} -> :ok),
              after: (5000 -> raise("still sending"))
    end
  end

  @doc "A photo as an upload leaves it."
  def prepared_photo(width \\ 40, height \\ 30) do
    {:ok, prepared} =
      width |> located_jpeg_fixture(height) |> SaveEquipmentBatchPhoto.prepare("IMG_1.jpeg")

    prepared
  end
end

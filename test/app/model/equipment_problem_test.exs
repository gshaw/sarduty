defmodule App.Model.EquipmentProblemTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.EquipmentProblem
  alias App.Repo

  setup do
    team = team_fixture()
    drawer = equipment_item_fixture(team, %{title: "Drawer 3", d4h_equipment_id: 300})

    found =
      equipment_item_fixture(team, %{
        title: "Headlamp 9",
        d4h_equipment_id: 401,
        d4h_container_id: 400
      })

    checklist = checklist_fixture(team, %{items: [drawer], contents: true, lines: ""})
    check = check_fixture(drawer, checklist, member_fixture(team))

    problem = fn attrs ->
      %{team_id: team.id, equipment_item_id: drawer.id, check_id: check.id, note: ""}
      |> Map.merge(attrs)
      |> then(&struct!(EquipmentProblem, &1))
      |> Repo.insert!()
    end

    %{team: team, found: found, problem: problem}
  end

  # Two checks of one drawer saved at once on two servers each find Headlamp 9.
  test "a container has one open Also here an item, so two checks can't both open it", ctx do
    also_here = %{found_item_id: ctx.found.id, line_text: "Also here: Headlamp 9"}
    also_here |> Map.put(:line_key, "a") |> ctx.problem.()

    assert_raise Ecto.ConstraintError, fn ->
      also_here |> Map.put(:line_key, "b") |> ctx.problem.()
    end
  end

  # close_moved/2 is one UPDATE, and Postgres checks `closed_at` again on each row it
  # locks, so Mark fixed on another server wins; this is the order a test can show.
  test "a sync leaves a problem that was fixed as it was, though its item is back", ctx do
    fixed_at = ~U[2026-12-18 10:00:00.000000Z]

    fixed =
      ctx.problem.(%{
        found_item_id: ctx.found.id,
        line_text: "Also here: Headlamp 9",
        line_key: "a",
        closed_at: fixed_at,
        closed_as: :fixed
      })

    ctx.found |> Ecto.Changeset.change(d4h_container_id: 300) |> Repo.update!()
    assert EquipmentProblem.close_moved(ctx.team.id, DateTime.utc_now()) == 0
    assert %{closed_as: :fixed, closed_at: ^fixed_at} = Repo.reload!(fixed)
  end
end

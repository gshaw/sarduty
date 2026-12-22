defmodule App.Model.EquipmentLabelTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.EquipmentItem
  alias App.Model.EquipmentLabel
  alias App.Model.EquipmentLabelRun
  alias App.Repo

  # Two prints at once on two servers: hold!/1 makes the second wait, and this is what
  # refuses a code if one ever doesn't.
  test "a team holds a code once, whatever its case, so two prints can't both reserve it" do
    %{team: team, user: user} = user_with_team_fixture()

    run =
      Repo.insert!(%EquipmentLabelRun{
        team_id: team.id,
        user_id: user.id,
        prefix: "CR-",
        first_number: "101"
      })

    label = fn code ->
      %EquipmentLabel{
        team_id: team.id,
        equipment_label_run_id: run.id,
        code: code,
        code_key: EquipmentItem.code_key(code)
      }
    end

    "CR-101" |> label.() |> Repo.insert!()
    assert_raise Ecto.ConstraintError, fn -> " cr-101" |> label.() |> Repo.insert!() end
  end
end

defmodule App.Model.SafetyReportFieldTest do
  use App.DataCase, async: true

  import App.DataFixtures

  alias App.Model.CustomField
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportField

  defp field(attrs \\ %{}),
    do:
      struct!(
        CustomField,
        Map.merge(%{d4h_custom_field_id: 1, title: "Field", field_type: "text"}, attrs)
      )

  defp offered(attrs) do
    attrs
    |> field()
    |> SafetyReportField.options()
    |> Enum.flat_map(fn
      {_group, list} when is_list(list) -> Enum.map(list, &elem(&1, 1))
      {_label, value} -> [value]
    end)
  end

  defp check(attrs, value), do: attrs |> field() |> SafetyReportField.check(value)

  test "a field starts on a team admin" do
    assert SafetyReportField.filled_by(field()) == :team_admin
    assert %{filled_by: :reporter} |> field() |> SafetyReportField.filled_by() == :reporter
  end

  test "D4H making a field restricted or mandatory moves it to a team admin" do
    restricted = %{filled_by: :reporter, restricted: true}
    mandatory = %{filled_by: :nobody, required: true}
    assert restricted |> field() |> SafetyReportField.filled_by() == :team_admin
    assert mandatory |> field() |> SafetyReportField.filled_by() == :team_admin
    assert SafetyReportField.reporter_fields([field(restricted)]) == []
  end

  test "never offers The person reporting on a restricted field, or Nobody on a mandatory one" do
    assert :reporter in offered(%{})
    assert :nobody in offered(%{})
    refute :reporter in offered(%{restricted: true})
    refute :nobody in offered(%{required: true})
    assert :accepter_email in offered(%{required: true})

    assert check(%{}, "reporter_name") == {:ok, :reporter_name}

    assert check(%{required: true, title: "Form 7"}, "nobody") ==
             {:error, "Form 7 is needed to accept"}

    assert {:error, _text} = check(%{restricted: true}, "reporter")
    assert {:error, _text} = check(%{}, "anything")
  end

  test "offers SAR Duty's fill-ins only on a text field, and refuses one elsewhere" do
    assert :reporter_email in offered(%{field_type: "text_area"})
    refute :reporter_email in offered(%{field_type: "date"})
    refute :accepter_name in offered(%{field_type: "single_choice"})
    assert {:error, _text} = check(%{field_type: "date"}, "reporter_email")

    date = %{field_type: "date", filled_by: :reporter_email}
    assert date |> field() |> SafetyReportField.filled_by() == :team_admin
  end

  test "fills in the reporter's and the accepter's name, mobile phone, and email" do
    fields =
      for {filled_by, id} <- [
            reporter_name: 1,
            reporter_phone: 2,
            reporter_email: 3,
            accepter_name: 4,
            accepter_phone: 5,
            accepter_email: 6
          ],
          do: field(%{d4h_custom_field_id: id, filled_by: filled_by})

    fields = [field(%{d4h_custom_field_id: 7, filled_by: :reporter}) | fields]
    cameron = %Member{name: "Cameron Ruiz", phone: "604-555-0101", email: "cameron@example.com"}
    alex = %Member{name: "Alex Chen", phone: nil, email: "alex@example.com"}

    assert SafetyReportField.fills(fields, cameron, alex, "alex@sfsar.ca") == %{
             "1" => "Cameron Ruiz",
             "2" => "604-555-0101",
             "3" => "cameron@example.com",
             "4" => "Alex Chen",
             "6" => "alex@example.com"
           }

    # Written in D4H, accepted by a SAR Duty admin who isn't a member: only their email.
    assert SafetyReportField.fills(fields, nil, nil, "admin@example.com") == %{
             "6" => "admin@example.com"
           }
  end

  test "lists the mandatory fields still empty" do
    fields = [
      field(%{d4h_custom_field_id: 1, required: true}),
      field(%{d4h_custom_field_id: 2, required: true}),
      field(%{d4h_custom_field_id: 3})
    ]

    assert [%{d4h_custom_field_id: 2}] =
             SafetyReportField.missing(fields, %{"1" => [5], "2" => ""})

    assert SafetyReportField.missing(fields, %{"1" => "x", "2" => [7]}) == []
  end

  test "names who wrote a report written in D4H from the reporter's name field" do
    fields = [field(%{d4h_custom_field_id: 9, filled_by: :reporter_name})]

    assert SafetyReportField.reporter_name(
             %SafetyReport{custom_values: %{"9" => "Jordan Lee"}},
             fields
           ) ==
             "Jordan Lee"

    assert SafetyReportField.reporter_name(%SafetyReport{custom_values: %{}}, fields) == nil
    assert SafetyReportField.reporter_name(%SafetyReport{custom_values: %{"9" => "x"}}, []) == nil
  end

  test "presets BCSARA's six reporter and approver fields by title, once" do
    %{team: team} = user_with_team_fixture()

    report = fn title, attrs ->
      custom_field_fixture(team, Map.merge(%{target: "safety_report", title: title}, attrs))
    end

    compiled = report.("Report compiled by", %{})
    approved = report.("E-mail of person who approved the report (if applicable)", %{})

    set =
      report.("Contact phone number of person who compiled the report", %{filled_by: :team_admin})

    other = report.("Was a WorkSafe BC form 7 completed?", %{})

    incident =
      custom_field_fixture(team, %{target: "incident", title: "Report compiled by"})

    :ok = SafetyReportField.preset(team.id)

    assert Repo.reload!(compiled).filled_by == :reporter_name
    assert Repo.reload!(approved).filled_by == :accepter_email
    assert Repo.reload!(set).filled_by == :team_admin
    assert Repo.reload!(other).filled_by == nil
    assert Repo.reload!(incident).filled_by == nil
  end
end

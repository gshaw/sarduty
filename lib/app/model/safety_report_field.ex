defmodule App.Model.SafetyReportField do
  @moduledoc """
  Who answers each of a team's safety report fields (#841): D4H's `HealthSafetyReport`
  custom fields, copied as App.Model.CustomField with target "safety_report". Each has a
  Filled in by, set on team settings' Safety reports tab:

  - **The person reporting**, asked on the form. Never a restricted field, which is for
    team admins.
  - **A team admin**, asked on the report before it's accepted. A field starts here.
  - **SAR Duty**, the name, mobile phone, or email of the member who wrote the report or
    of the team admin who accepts it, filled in as it's accepted.
  - **Nobody**, not asked in SAR Duty. Never a mandatory field: D4H won't approve a report
    with one empty (#841 live test 3).
  """

  import Ecto.Query

  alias App.Model.CustomField
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Repo

  @target "safety_report"

  @fills [
    :reporter_name,
    :reporter_phone,
    :reporter_email,
    :accepter_name,
    :accepter_phone,
    :accepter_email
  ]

  # BCSARA's six reporter and approver fields, matched by title on any team: NB's are
  # like them with other titles, set by hand.
  @presets %{
    "Report compiled by" => :reporter_name,
    "Contact phone number of person who compiled the report" => :reporter_phone,
    "E-mail of person who compiled the report" => :reporter_email,
    "Report approved by (if applicable)" => :accepter_name,
    "Contact phone number of person who approved the report (if applicable)" => :accepter_phone,
    "E-mail of person who approved the report (if applicable)" => :accepter_email
  }

  @doc "The team's report fields, in D4H's order. Archived ones are left out."
  def get_all(team_id), do: CustomField.get_all(team_id, @target)

  @doc """
  Who answers `field`: nil is a team admin. So is a field D4H made restricted after it
  was set to The person reporting, or mandatory after it was set to Nobody: the copy
  keeps what was set, and D4H's change wins.
  """
  def filled_by(%CustomField{filled_by: nil}), do: :team_admin
  def filled_by(%CustomField{filled_by: :reporter, restricted: true}), do: :team_admin
  def filled_by(%CustomField{filled_by: :nobody, required: true}), do: :team_admin

  def filled_by(%CustomField{filled_by: filled_by} = field) when filled_by in @fills,
    do: if(text?(field), do: filled_by, else: :team_admin)

  def filled_by(%CustomField{filled_by: filled_by}), do: filled_by

  # A name, phone, or email is text: D4H refuses it in a date, number, or choice.
  defp text?(%CustomField{field_type: type}), do: type in ["text", "text_area"]

  def reporter_fields(fields), do: Enum.filter(fields, &(filled_by(&1) == :reporter))

  def team_admin_fields(fields), do: Enum.filter(fields, &(filled_by(&1) == :team_admin))

  def filled_fields(fields), do: Enum.filter(fields, &(filled_by(&1) in @fills))

  @doc """
  What Filled in by offers for `field`, as options for a select, SAR Duty's in a group:
  never The person reporting on a restricted field, never SAR Duty's on one that isn't
  text, and never Nobody on a mandatory one.
  """
  def options(%CustomField{} = field) do
    reporter = if field.restricted, do: [], else: [{label(:reporter), :reporter}]
    fills = if text?(field), do: [{"SAR Duty", Enum.map(@fills, &{label(&1), &1})}], else: []
    nobody = if field.required, do: [], else: [{label(:nobody), :nobody}]

    reporter ++ [{label(:team_admin), :team_admin}] ++ fills ++ nobody
  end

  def label(:reporter), do: "The person reporting"
  def label(:team_admin), do: "A team admin"
  def label(:nobody), do: "Nobody"
  def label(:reporter_name), do: "Reporter's name"
  def label(:reporter_phone), do: "Reporter's mobile phone"
  def label(:reporter_email), do: "Reporter's email"
  def label(:accepter_name), do: "Accepting team admin's name"
  def label(:accepter_phone), do: "Accepting team admin's mobile phone"
  def label(:accepter_email), do: "Accepting team admin's email"

  @doc """
  Whether `filled_by`, as the form sends it, is one `field` may take: `{:ok, atom}` or
  `{:error, text}`.
  """
  def check(%CustomField{} = field, filled_by) do
    found =
      field
      |> flat_options()
      |> Enum.find(fn {_label, value} -> to_string(value) == filled_by end)

    case found do
      {_label, value} -> {:ok, value}
      nil when filled_by == "nobody" -> {:error, "#{field.title} is needed to accept"}
      nil -> {:error, "Select who fills in #{field.title}"}
    end
  end

  defp flat_options(field) do
    field
    |> options()
    |> Enum.flat_map(fn
      {_label, list} when is_list(list) -> list
      option -> [option]
    end)
  end

  @doc """
  Sets BCSARA's six reporter and approver fields to their SAR Duty answer, matched by
  title, on any of the team's report fields no one has set yet. `:ok`.
  """
  def preset(team_id) do
    for {title, filled_by} <- @presets do
      CustomField
      |> where([f], f.team_id == ^team_id and f.target == @target and f.title == ^title)
      |> where([f], is_nil(f.filled_by))
      |> Repo.update_all(set: [filled_by: filled_by])
    end

    :ok
  end

  @doc """
  Pure. What SAR Duty fills in for `fields` as `%{d4h_field_id => text}`: the reporter's
  from `reporter`, the member who wrote it, and the accepter's from `accepter`, the team
  admin's member, or their `email` when they aren't one. A detail nobody has is left out,
  so a report written in D4H keeps its own answer.
  """
  def fills(fields, %Member{} = reporter, accepter, email) do
    fills(
      fields,
      %{name: reporter.name, phone: reporter.phone, email: reporter.email},
      accepter,
      email
    )
  end

  def fills(fields, reporter, accepter, email) do
    accepter =
      case accepter do
        %Member{} = member -> %{name: member.name, phone: member.phone, email: member.email}
        nil -> %{name: nil, phone: nil, email: email}
      end

    reporter = reporter || %{name: nil, phone: nil, email: nil}

    for field <- filled_fields(fields),
        value = fill(filled_by(field), reporter, accepter),
        value not in [nil, ""],
        into: %{},
        do: {Integer.to_string(field.d4h_custom_field_id), value}
  end

  defp fill(:reporter_name, reporter, _accepter), do: reporter.name
  defp fill(:reporter_phone, reporter, _accepter), do: reporter.phone
  defp fill(:reporter_email, reporter, _accepter), do: reporter.email
  defp fill(:accepter_name, _reporter, accepter), do: accepter.name
  defp fill(:accepter_phone, _reporter, accepter), do: accepter.phone
  defp fill(:accepter_email, _reporter, accepter), do: accepter.email

  @doc """
  Pure. The mandatory fields still empty in `values`, those D4H needs before it approves
  a report, in D4H's order.
  """
  def missing(fields, values) do
    values = values || %{}

    Enum.filter(fields, fn field ->
      field.required and empty?(values[Integer.to_string(field.d4h_custom_field_id)])
    end)
  end

  defp empty?(value) when is_list(value), do: Enum.all?(value, &(&1 in [nil, ""]))
  defp empty?(value), do: value in [nil, ""]

  @doc """
  Who wrote a report written in D4H, which has no field for it: the text of the field
  set to the reporter's name, or nil.
  """
  def reporter_name(%SafetyReport{custom_values: values}, fields) do
    case Enum.find(fields, &(filled_by(&1) == :reporter_name)) do
      nil -> nil
      field -> text((values || %{})[Integer.to_string(field.d4h_custom_field_id)])
    end
  end

  defp text(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: value)
  defp text(_value), do: nil
end

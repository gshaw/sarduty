defmodule App.Model.SafetyReport do
  use App, :model

  alias App.Accounts.User
  alias App.Adapter.D4H
  alias App.Field.TrimmedString
  alias App.Model.Activity
  alias App.Model.ChangeSet
  alias App.Model.ChangeSetRow
  alias App.Model.Coordinate
  alias App.Model.Member
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportCategory
  alias App.Model.SafetyReportFile
  alias App.Model.SafetyReportSeverity
  alias App.Model.Team
  alias App.Repo

  # One of the team's safety reports (#841): a member's, written in SAR Duty, or a copy of
  # one written in D4H, kept by App.Operation.RefreshD4HData.UpsertSafetyReports. A
  # member's waits in SAR Duty until a team admin accepts it into D4H, or declines it with
  # a reason the member sees; a declined one never reaches D4H. Accepted is approved in
  # D4H. Reports hold injuries and illness, so only team admins and the member who wrote
  # one see it. `custom_values` is keyed by the D4H field id, as an activity's are.
  schema "safety_reports" do
    belongs_to :team, Team
    field :d4h_safety_report_id, :integer
    field :status, Ecto.Enum, values: [:waiting, :accepted, :declined], default: :waiting
    # Who wrote it, nil for one written in D4H, whose report has no field for it.
    belongs_to :member, Member
    belongs_to :activity, Activity
    field :d4h_category_id, :integer
    field :d4h_severity_id, :integer
    field :starts_at, :utc_datetime
    field :address, :string, redact: true
    field :coordinate, :string, redact: true
    field :description, :string, redact: true
    field :cause, :string, redact: true
    field :measures, :string, redact: true
    field :custom_values, :map, default: %{}, redact: true
    belongs_to :decided_by_user, User
    field :decided_at, :utc_datetime_usec
    field :decline_reason, TrimmedString, redact: true
    # The last change set that sent it to D4H, kept so Send again sends only its steps
    # left.
    belongs_to :change_set, ChangeSet
    # The file store's token for its photos and PDFs while it waits (docs/files.md).
    field :files_token, :string
    has_many :files, SafetyReportFile, preload_order: [asc: :id]
    # Its photos and PDFs in D4H, oldest first, as `document/1` keeps them: the files stay
    # in D4H and open through SAR Duty, as a certificate does.
    field :documents, {:array, :map}, default: [], redact: true
    field :starts_at_local, :naive_datetime, virtual: true
    timestamps(type: :utc_datetime_usec)
  end

  @max_text 5000

  @doc """
  What the form sends: the activity, when and where, the category and severity, and the
  three texts. `choices` has the `activity_ids`, `category_ids`, and `severity_ids` it
  may pick, and `timezone`, the team's, for When.
  """
  def changeset(%SafetyReport{} = report, params, choices) do
    report
    |> cast(params, [
      :activity_id,
      :starts_at_local,
      :address,
      :coordinate,
      :d4h_category_id,
      :d4h_severity_id,
      :description,
      :cause,
      :measures
    ])
    |> update_change(:address, &blank_to_nil/1)
    |> update_change(:coordinate, &blank_to_nil/1)
    |> Coordinate.put_pin(:address)
    |> texts()
    |> validate_required([:starts_at_local], message: "Enter when it happened")
    |> validate_required([:d4h_category_id], message: "Select a category")
    |> validate_required([:d4h_severity_id], message: "Select a severity")
    |> validate_required([:description], message: "Enter what happened")
    |> validate_inclusion(:activity_id, choices.activity_ids, message: "Select an activity")
    |> validate_inclusion(:d4h_category_id, choices.category_ids, message: "Select a category")
    |> validate_inclusion(:d4h_severity_id, choices.severity_ids, message: "Select a severity")
    |> validate_length(:address, max: 100, message: "Keep it under 100 characters")
    |> put_starts_at(choices.timezone)
    |> App.Validate.in_field_order([
      :activity_id,
      :starts_at_local,
      :address,
      :d4h_category_id,
      :d4h_severity_id,
      :description,
      :cause,
      :measures
    ])
  end

  @doc """
  Puts the form's `answers` to the report's fields, by D4H field id, over what it has:
  nil takes one away.
  """
  def put_answers(changeset, answers) when answers == %{}, do: changeset

  def put_answers(changeset, answers) do
    values =
      (get_field(changeset, :custom_values) || %{})
      |> Map.merge(answers)
      |> Map.reject(fn {_id, value} -> is_nil(value) end)

    put_change(changeset, :custom_values, values)
  end

  defp texts(changeset) do
    Enum.reduce([:description, :cause, :measures], changeset, fn field, changeset ->
      changeset
      |> update_change(field, &trim/1)
      |> validate_length(field, max: @max_text, message: "Keep it under 5,000 characters")
    end)
  end

  # The form shows the minute, so the minute it opened on keeps the time as it was.
  defp put_starts_at(changeset, timezone) do
    opened = starts_at_local(changeset.data, timezone)

    case get_field(changeset, :starts_at_local) do
      nil -> changeset
      ^opened -> changeset
      local -> put_change(changeset, :starts_at, to_utc(local, timezone))
    end
  end

  defp to_utc(local, timezone) do
    local
    |> NaiveDateTime.to_date()
    |> Service.Convert.local_to_utc(local_time(local), timezone)
    |> DateTime.truncate(:second)
  end

  defp local_time(naive), do: %{NaiveDateTime.to_time(naive) | second: 0, microsecond: {0, 0}}

  @doc "When it happened on the team's clock, for the form."
  def starts_at_local(%SafetyReport{starts_at: nil}, _timezone), do: nil

  def starts_at_local(%SafetyReport{starts_at: at}, timezone) do
    {date, time} = Service.Convert.utc_to_local(at, timezone)
    NaiveDateTime.new!(date, %{time | second: 0, microsecond: {0, 0}})
  end

  defp blank_to_nil(text) when is_binary(text),
    do: if(String.trim(text) == "", do: nil, else: String.trim(text))

  defp blank_to_nil(value), do: value

  # D4H keeps the texts as typed (#841 live test 2), so only the ends are trimmed.
  defp trim(text) when is_binary(text),
    do: if(String.trim(text) == "", do: nil, else: String.trim(text))

  defp trim(value), do: value

  def decline_changeset(%SafetyReport{} = report, reason, user, now) do
    report
    |> cast(%{decline_reason: reason}, [:decline_reason])
    |> change(status: :declined, decided_by_user_id: user.id, decided_at: now)
    |> validate_required([:decline_reason], message: "Enter a reason")
    |> validate_length(:decline_reason, max: 300, message: "Keep it under 300 characters")
  end

  @doc """
  What a report keeps of one of its files in D4H: `%{"d4h_document_id", "title",
  "file_type"}`, from a `%D4H.Document{}`, or from a file an accept sent.
  """
  def document(%D4H.Document{} = document),
    do: document(document.d4h_document_id, document.title, document.file_type)

  def document(%SafetyReportFile{} = file),
    do: document(file.d4h_document_id, file.file_name, file.content_type)

  defp document(id, title, file_type),
    do: %{"d4h_document_id" => id, "title" => title(title), "file_type" => file_type}

  defp title(title) when title in [nil, ""], do: "File"
  defp title(title), do: title

  @doc "One of its files in D4H, by D4H id as a string, or nil."
  def find_document(%SafetyReport{documents: documents}, d4h_document_id),
    do: Enum.find(documents, &(to_string(&1["d4h_document_id"]) == d4h_document_id))

  @doc """
  The files it has waiting in SAR Duty that its D4H list doesn't have yet: all of them
  until an accept sends them, and only the ones left after a send that didn't finish.
  """
  def waiting_files(%SafetyReport{files: files, documents: documents}) do
    in_d4h = MapSet.new(documents, & &1["d4h_document_id"])
    Enum.reject(files, &(&1.d4h_document_id && MapSet.member?(in_d4h, &1.d4h_document_id)))
  end

  def photo_document?(%{"file_type" => "image/" <> _subtype}), do: true
  def photo_document?(_document), do: false

  @doc "Whether D4H has it: written there, or accepted into it, even with steps left."
  def in_d4h?(%SafetyReport{d4h_safety_report_id: id}), do: not is_nil(id)

  @doc "Whether the member who wrote it can change it: while it waits and isn't in D4H."
  def member_can_change?(%SafetyReport{status: :waiting} = report), do: not in_d4h?(report)
  def member_can_change?(%SafetyReport{}), do: false

  @doc "Whether the member who wrote it can delete it: as they can change it, or once declined."
  def member_can_delete?(%SafetyReport{status: :declined}), do: true
  def member_can_delete?(%SafetyReport{} = report), do: member_can_change?(report)

  @doc """
  Whether a team admin can decline it, or delete it as a duplicate or a test: while it
  waits and isn't in D4H. SAR Duty never deletes a report D4H has (#841 pick 9).
  """
  def can_decline?(%SafetyReport{} = report), do: member_can_change?(report)

  @doc """
  Whether `member` wrote it: a team admin's own report, which another team admin should
  accept (#697). Nil, a user who isn't one of the team's members, has none.
  """
  def own?(%SafetyReport{member_id: id}, %Member{id: id}) when is_integer(id), do: true
  def own?(%SafetyReport{}, _member), do: false

  @doc """
  The team's reports in `status`, with their members and activities: waiting ones oldest
  first, to accept in turn, and the rest newest first by when they happened.
  """
  def get_all_for_team(%Team{} = team, status) do
    SafetyReport
    |> where([r], r.team_id == ^team.id and r.status == ^status)
    |> order_by_status(status)
    |> preload([:member, :activity, :decided_by_user])
    |> Repo.all()
  end

  @doc "The team's accepted reports, newest first, one with no date last."
  def accepted(%Team{} = team), do: get_all_for_team(team, :accepted)

  defp order_by_status(query, :waiting), do: order_by(query, [r], asc: r.inserted_at, asc: r.id)

  defp order_by_status(query, _status),
    do: order_by(query, [r], desc_nulls_last: r.starts_at, desc: r.id)

  @doc "The reports on `activity`, newest first by when they happened."
  def get_all_for_activity(%Activity{} = activity) do
    SafetyReport
    |> where([r], r.team_id == ^activity.team_id and r.activity_id == ^activity.id)
    |> order_by([r], desc_nulls_last: r.starts_at, desc: r.id)
    |> Repo.all()
  end

  @doc "The member's own reports, newest first by when they happened."
  def get_all_for_member(%Member{} = member) do
    SafetyReport
    |> where([r], r.team_id == ^member.team_id and r.member_id == ^member.id)
    |> order_by([r], desc_nulls_last: r.starts_at, desc: r.id)
    |> preload(:activity)
    |> Repo.all()
  end

  @doc "The member's declined reports, which they see until they delete them."
  def get_declined_for_member(%Member{} = member) do
    SafetyReport
    |> where([r], r.team_id == ^member.team_id and r.member_id == ^member.id)
    |> where([r], r.status == :declined)
    |> order_by([r], desc_nulls_last: r.decided_at, desc: r.id)
    |> Repo.all()
  end

  @doc """
  How many of the team's reports are in each status, with every status there, and
  `:yours`, `member`'s own, or 0 without one.
  """
  def count_by_status(%Team{} = team, member) do
    counts =
      SafetyReport
      |> where([r], r.team_id == ^team.id)
      |> group_by([r], r.status)
      |> select([r], {r.status, count(r.id)})
      |> Repo.all()
      |> Map.new()

    yours =
      case member do
        %Member{id: id} ->
          SafetyReport
          |> where([r], r.team_id == ^team.id and r.member_id == ^id)
          |> Repo.aggregate(:count)

        nil ->
          0
      end

    %{waiting: 0, accepted: 0, declined: 0}
    |> Map.merge(counts)
    |> Map.put(:yours, yours)
  end

  @doc """
  How many waiting reports ask for `member`, a team admin: all but their own,
  which another team admin should accept (#697). With no other team admin, their own
  count too. A nil member, a SAR Duty admin who isn't on the team, has none of their own.
  One written in D4H and not approved is counted too: Safety reports lists it as Waiting.
  """
  def count_to_accept(%Team{} = team, member, now) do
    SafetyReport
    |> where([r], r.team_id == ^team.id and r.status == :waiting)
    |> without_own(member, Member.other_managers?(team, member, now))
    |> Repo.aggregate(:count)
  end

  defp without_own(query, %Member{id: id}, true),
    do: where(query, [r], is_nil(r.member_id) or r.member_id != ^id)

  defp without_own(query, _member, _other_managers?), do: query

  @link_salt "safety report link"

  @doc """
  The token on the email's link to a report, naming its team and id, so a link to one
  since deleted can say so without saying whether another team has that id.
  """
  def link_token(%SafetyReport{team_id: team_id, id: id}),
    do: Phoenix.Token.sign(Web.Endpoint, @link_salt, [team_id, id])

  @doc "Whether `token` is the email's link to report `id` on `team`."
  def link?(%Team{id: team_id}, id, token) when is_binary(token) do
    case Phoenix.Token.verify(Web.Endpoint, @link_salt, token, max_age: :infinity) do
      {:ok, [^team_id, link_id]} -> to_string(link_id) == to_string(id)
      _other -> false
    end
  end

  def link?(_team, _id, _token), do: false

  @doc "Whether the team has a report with `id`, as a URL gives it."
  def exists?(%Team{} = team, id) do
    case id |> to_string() |> Integer.parse() do
      {id, ""} ->
        SafetyReport |> where([r], r.team_id == ^team.id and r.id == ^id) |> Repo.exists?()

      _other ->
        false
    end
  end

  @doc "One of the team's reports, with what its page shows. Raises."
  def find!(%Team{} = team, id) do
    SafetyReport
    |> Repo.get_by!(id: id, team_id: team.id)
    |> Repo.preload([:member, :activity, :decided_by_user, :files, change_set: :rows])
  end

  @doc "One of the member's own reports. Raises."
  def find_for_member!(%Member{} = member, id) do
    SafetyReport
    |> Repo.get_by!(id: id, team_id: member.team_id, member_id: member.id)
    |> Repo.preload([:member, :activity, :decided_by_user, :files, change_set: :rows])
  end

  @doc """
  The steps its last change set has left, after a send that didn't finish: `[]` when
  there are none. A report D4H never took has none: accepting it again sends it as it is
  now.
  """
  def steps_left(%SafetyReport{
        d4h_safety_report_id: id,
        change_set: %ChangeSet{discarded_at: nil, rows: rows}
      })
      when is_integer(id) and is_list(rows),
      do: Enum.filter(rows, &(&1.status in [:proposed, :failed]))

  def steps_left(%SafetyReport{}), do: []

  @doc "What a step says when the store lost its file before it reached D4H."
  def lost_text(file_name), do: "SAR Duty did not keep #{file_name}, so it was not sent."

  @doc """
  The steps left that wait on a team admin to go on without a file the store lost.
  """
  def paused_files(%SafetyReport{} = report) do
    for %ChangeSetRow{action: :attach_safety_report_document, status: :failed} = row <-
          steps_left(report),
        row.error == lost_text(row.new_value["file_name"]),
        do: row
  end

  @doc """
  The names of the files its last change set went on without, because the store lost
  them before they reached D4H.
  """
  def lost_files(%SafetyReport{change_set: %ChangeSet{rows: rows}}) when is_list(rows) do
    for %ChangeSetRow{action: :attach_safety_report_document, status: :applied} = row <- rows,
        is_nil(row.d4h_record_id),
        do: row.new_value["file_name"]
  end

  def lost_files(%SafetyReport{}), do: []

  @doc """
  The team's category and severity titles, as `%{categories: %{d4h_id => title},
  severities: %{d4h_id => title}}`.
  """
  def titles(%Team{} = team) do
    %{
      categories: titles(SafetyReportCategory, :d4h_category_id, team),
      severities: titles(SafetyReportSeverity, :d4h_severity_id, team)
    }
  end

  defp titles(schema, key, team) do
    schema
    |> where([r], r.team_id == ^team.id)
    |> select([r], {field(r, ^key), r.title})
    |> Repo.all()
    |> Map.new()
  end

  @doc "The team's categories, as options for a select: `[{title, d4h_id}]`, A to Z."
  def category_options(%Team{} = team), do: options(SafetyReportCategory, :d4h_category_id, team)

  # D4H's six default severities as a scale, loss last. Their scores don't order them:
  # Nil and Fatality both score 1.
  @severity_scale [
    "Nil",
    "Minor First Aid Only",
    "Medical Treatment",
    "Severe Injuries",
    "Fatality",
    "Damage (Loss)"
  ]

  @doc """
  The team's severities, as options for a select, least severe first: D4H's defaults as a
  scale, then any others by score.
  """
  def severity_options(%Team{} = team) do
    SafetyReportSeverity
    |> where([r], r.team_id == ^team.id)
    |> order_by([r], asc_nulls_last: r.score, asc: r.title)
    |> Repo.all()
    |> Enum.sort_by(&severity_rank/1)
    |> Enum.map(&{&1.title, &1.d4h_severity_id})
  end

  defp severity_rank(%SafetyReportSeverity{title: title}),
    do: Enum.find_index(@severity_scale, &(&1 == title)) || length(@severity_scale)

  defp options(schema, key, team) do
    schema
    |> where([r], r.team_id == ^team.id)
    |> order_by([r], asc: r.title)
    |> select([r], {r.title, field(r, ^key)})
    |> Repo.all()
  end

  @doc "Its category's title, or nil when D4H no longer lists it."
  def category(%SafetyReport{d4h_category_id: id}, titles), do: titles.categories[id]

  @doc "Its severity's title, or nil when D4H no longer lists it."
  def severity(%SafetyReport{d4h_severity_id: id}, titles), do: titles.severities[id]

  @doc """
  What a report is called: its category and the day it happened, as "Near Miss, Oct 30,
  2026"; the category alone with no date; and "Safety report" for a category D4H no
  longer lists.
  """
  def title(%SafetyReport{} = report, titles, timezone) do
    name = category(report, titles) || "Safety report"

    case report.starts_at do
      nil -> name
      at -> "#{name}, #{Service.Format.date_short(at, timezone)}"
    end
  end
end

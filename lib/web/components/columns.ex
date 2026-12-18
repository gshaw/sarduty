defmodule Web.Components.Columns do
  @moduledoc """
  The standard columns (#740): one cell for each column that recurs across tables, so it
  reads the same on every page. Put each in a `<:col>` labelled with the column's name.

  A record column is a record's name linked to its page, with the badge for its state:
  Member, Activity, Item, Qualification, and Group. A value column is one formatter and
  one alignment: Where, Date, Expires, Hours (right), and Last attended.
  Web.StandardColumnsTest fails on one built by hand. /styles/table shows them all.
  """
  use Web, :function_component

  import Web.Components.A
  import Web.Components.D4H, only: [activity_title: 1, activity_kind_mark: 1]
  import Web.Components.Standing, only: [standing_badge: 1]

  alias App.Model.Activity
  alias App.Model.EquipmentItem
  alias App.Operation.BuildGroupRulePreview
  alias App.ViewData.EquipmentList
  alias Service.Format
  alias Web.Components.ActivityPanel

  attr :member, :map, required: true, doc: "with `id` and `name`"
  attr :team, :any, required: true

  attr :standing, :any,
    default: :active,
    doc:
      "from Standing.visible_by_member/4 on a page members can open, else by_member/3; nil is active"

  attr :path, :string, default: nil, doc: "the link, such as a tab; the member page by default"

  attr :label_for, :string,
    default: nil,
    doc: "the row's checkbox: the name labels it rather than links"

  attr :link, :boolean, default: true, doc: "false for the name alone, such as on a scanner"
  attr :id, :string, default: nil, doc: "the badge's id"
  attr :you, :boolean, default: false, doc: "the person reading: a You badge"

  @doc "Member: the name, linked to the member's page, the standing badge, and You."
  def member_cell(assigns) do
    ~H"""
    <span class="with-badge">
      <span class="whitespace-nowrap">
        <label :if={@label_for} for={@label_for}>{@member.name}</label>
        <span :if={!@label_for and !@link}>{@member.name}</span>
        <.a :if={!@label_for and @link} navigate={@path || ~p"/teams/#{@team}/members/#{@member.id}"}>{@member.name}</.a>
      </span>
      <.standing_badge id={@id} standing={@standing || :active} />
      <.badge :if={@you} id={@id && "#{@id}-you"} kind={:primary}>You</.badge>
    </span>
    """
  end

  attr :activity, :map, required: true, doc: "with `id`, `ref_id`, `title`, and its kind"
  attr :team, :any, required: true
  attr :path, :string, default: nil, doc: "the link, such as a tab; the activity page by default"
  attr :kind, :boolean, default: true, doc: "false when the table has a Kind column"

  attr :draft, :boolean,
    default: true,
    doc: "false for a member, for whom an unpublished activity is a team admin's to-do"

  attr :now, :any, default: nil, doc: "the time now, when the page has one"

  attr :counts, :map,
    default: nil,
    doc:
      "`Attendance.reply_counts/2`'s for the activity, for its badge (#447): the Activities list"

  @doc ~s(Activity: "ref: title", linked to the activity, Draft once it has finished unpublished, and its kind.)
  def activity_cell(assigns) do
    assigns = assign(assigns, :now, assigns.now || DateTime.utc_now())

    ~H"""
    <span class="with-badge">
      <.a navigate={@path || ~p"/teams/#{@team}/activities/#{@activity.id}"}><.activity_title activity={
        @activity
      } /></.a>
      <ActivityPanel.need_badge
        :if={@counts}
        id={"activity-#{@activity.id}-need"}
        activity={@activity}
        counts={@counts}
        now={@now}
      />
      <.badge :if={@draft and Activity.finished_draft?(@activity, @now)}>Draft</.badge>
      <.activity_kind_mark :if={@kind} activity={@activity} />
    </span>
    """
  end

  attr :item, :map, required: true, doc: "an EquipmentItem"
  attr :team, :any, default: nil, doc: "for the link"
  attr :link, :boolean, default: true, doc: "false for the name alone, such as on a scanner"

  attr :path, :string,
    default: nil,
    doc: "the link, such as a draft's page in a batch; the item page by default"

  attr :status, :boolean,
    default: true,
    doc: "false where the stat switch's tile already names the status, such as Lost"

  @doc "Item: the title, linked to the item, and its status unless it's operational."
  def item_cell(assigns) do
    ~H"""
    <span class="with-badge">
      <.a :if={@link} navigate={@path || ~p"/teams/#{@team}/equipment/#{@item.id}"}>{@item.title}</.a>
      <span :if={!@link}>{@item.title}</span>
      <.item_status :if={@status} item={@item} />
    </span>
    """
  end

  attr :item, :map, required: true

  @doc """
  An item's status badge, in its row and on its page: red for unserviceable or lost, grey
  for retired, and nothing when operational.
  """
  def item_status(%{item: %{status: "operational"}} = assigns), do: ~H""

  def item_status(%{item: %{status: status}} = assigns)
      when status in ["unserviceable", "lost"] do
    ~H"""
    <.badge kind={:danger}>{EquipmentItem.status_label(@item.status)}</.badge>
    """
  end

  def item_status(assigns) do
    ~H"""
    <.badge>{EquipmentItem.status_label(@item.status)}</.badge>
    """
  end

  attr :qualification, :map, required: true, doc: "with `id` and `title`"
  attr :team, :any, required: true

  attr :link, :boolean,
    default: true,
    doc: "false for a member: qualification pages are for team admins"

  @doc "Qualification: the title, linked to the qualification."
  def qualification_cell(assigns) do
    ~H"""
    <.a :if={@link} navigate={~p"/teams/#{@team}/qualifications/#{@qualification.id}"}>{@qualification.title}</.a>
    <span :if={!@link}>{@qualification.title}</span>
    """
  end

  attr :group, :map, required: true, doc: "with `id` and `title`"
  attr :team, :any, default: nil, doc: "for the link"
  attr :link, :boolean, default: true, doc: "false for a member: group pages are for team admins"

  @doc "Group: the title, linked to the group."
  def group_cell(assigns) do
    ~H"""
    <.a :if={@link} navigate={~p"/teams/#{@team}/groups/#{@group.id}"}>{@group.title}</.a>
    <span :if={!@link}>{@group.title}</span>
    """
  end

  attr :row, :map, required: true, doc: "from EquipmentList.rows/1 or held_rows/1"
  attr :team, :any, required: true

  attr :under, :atom,
    values: [nil, :place, :holder],
    default: nil,
    doc: "what the page or the table's heading already names, so the cell leaves it out"

  attr :team_admin?, :boolean, default: false, doc: "links the place: its page is team admins'"

  @doc """
  Where: an item's place, or "With" who has it, then each item it's inside, such as
  "Hall › Truck 1". Each links to its page, the place for team admins only. An item's own
  page shows it too.
  """
  def where_cell(assigns) do
    %{row: row, team: team, under: under, team_admin?: team_admin?} = assigns

    parts =
      for {{text, record}, index} <- row |> where_parts(under) |> Enum.with_index() do
        %{
          before: if(index > 0, do: " › ", else: held_with(record, under)),
          text: text,
          path: record_path(team, record, team_admin?)
        }
      end

    assigns = assign(assigns, :parts, parts)

    ~H"""
    <span :for={part <- @parts}>{part.before}<.a :if={part.path} navigate={part.path}>{part.text}</.a><span :if={
      !part.path
    }>{part.text}</span></span>
    """
  end

  defp held_with({:member, _id}, nil), do: "With "
  defp held_with(_record, _under), do: nil

  defp where_parts(row, nil), do: EquipmentList.where_parts(row)
  defp where_parts(%{holder: nil} = row, :place), do: EquipmentList.inside_parts(row)
  defp where_parts(row, :place), do: EquipmentList.where_parts(row)
  defp where_parts(row, :holder), do: EquipmentList.inside_parts(row)

  defp record_path(team, {:member, id}, _admin?), do: ~p"/teams/#{team}/members/#{id}"
  defp record_path(team, {:item, id}, _admin?), do: ~p"/teams/#{team}/equipment/#{id}"
  defp record_path(team, {:place, id}, true), do: ~p"/teams/#{team}/equipment/places/#{id}"
  defp record_path(_team, _place_or_none, _admin?), do: nil

  attr :value, :any, default: nil, doc: "a DateTime, shown in `timezone`, or a Date"

  attr :activity, :map,
    default: nil,
    doc: "an activity in place of `value`: its start, or its month for a chore activity"

  attr :timezone, :string, required: true

  attr :times, :boolean,
    default: false,
    doc: "with `activity`, its start and end under the date: the Activities list only"

  @doc """
  Date: "Mar 1, 2026" in the team's zone. Given an activity, "Oct 2026" for a chore
  activity, which stands for its month. Left, `w-px whitespace-nowrap`, or date_fit/2 in a
  table that filters.
  """
  def date_cell(%{activity: %{} = activity} = assigns) do
    %{started_at: started_at, finished_at: finished_at} = activity

    assigns =
      assign(assigns,
        chores?: Activity.logged?(activity),
        days_later: Service.Convert.days_later(started_at, finished_at, assigns.timezone)
      )

    ~H"""
    <%= if @chores? do %>
      {Format.month_year(@activity.started_at, @timezone)}
    <% else %>
      {date(@activity.started_at, @timezone)}
      <div :if={@times} class="hint">
        {Format.time_range(@activity.started_at, @activity.finished_at, @timezone)}<sup
          :if={@days_later > 0}
          aria-hidden="true"
        >+{@days_later}</sup><span :if={@days_later > 0} class="sr-only">, ending {Format.days(
          @days_later
        )} later</span>
      </div>
    <% end %>
    """
  end

  def date_cell(assigns) do
    ~H"""
    {date(@value, @timezone)}
    """
  end

  defp date(nil, _timezone), do: nil
  defp date(%Date{} = date, _timezone), do: Format.date_short(date)
  defp date(datetime, timezone), do: Format.date_short(datetime, timezone)

  attr :value, :any, required: true, doc: "when it ends, a DateTime or nil for never"
  attr :now, :any, default: nil, doc: "the time now, when the page has one"
  attr :timezone, :string, required: true

  @doc """
  Expires: the date, "Expired" before it once past, and the days left within
  #{BuildGroupRulePreview.expiring_days()} days, the window group rules warn in. Left,
  `w-px whitespace-nowrap`, or expires_fit/1 in a table that filters.
  """
  def expires_cell(assigns) do
    now = assigns.now || DateTime.utc_now()
    assigns = assign(assigns, :expiry, BuildGroupRulePreview.expiry(assigns.value, now))

    ~H"""
    <span class="with-badge">
      <span>{if @expiry == :expired, do: "Expired "}{date(@value, @timezone)}</span>
      <.badge :if={is_integer(@expiry)} kind={:warning}>{Format.days_left(@expiry)}</.badge>
    </span>
    """
  end

  attr :minutes, :any, required: true, doc: "nil for a blank cell"

  @doc """
  Hours: "2h 30m", from Format.duration/1. Right-aligned, `w-px whitespace-nowrap`, or
  hours_fit/1 in a table that filters.
  """
  def hours_cell(assigns) do
    ~H"""
    {@minutes && Format.duration(@minutes)}
    """
  end

  attr :value, :any, required: true, doc: "when they last attended, or nil"
  attr :now, :any, default: nil, doc: "the time now, when the page has one"
  attr :timezone, :string, required: true
  attr :id, :string, default: nil

  @doc """
  Last attended: "12 days ago", or "Never", with the date on hover. Left,
  `w-px whitespace-nowrap`, or last_attended_fit/0 in a table that filters.
  """
  def last_attended_cell(assigns) do
    ~H"""
    <span id={@id} title={date(@value, @timezone)}>
      {Format.days_ago(@value, @now || DateTime.utc_now(), @timezone) || "Never"}
    </span>
    """
  end

  # The fits (/styles/table#fit): each value column's longest values, rendered as its cell
  # renders them, for `<:col fit={…}>` in a table that filters. A record column has none:
  # it takes the rest of the width.

  @doc """
  Date's fit: the 28th of every month, as date_cell/1 renders it, since which month is
  widest depends on the font. `times: true` adds the times under it, ending the next day.
  """
  def date_fit(timezone, opts \\ []) do
    times = Keyword.get(opts, :times, false)

    for day <- widest_days() do
      start = DateTime.new!(day, ~T[20:08:00], timezone)
      finish = day |> Date.add(1) |> DateTime.new!(~T[23:59:00], timezone)
      activity = %{activity_kind: "exercise", started_at: start, finished_at: finish}

      date_cell(%{
        __changed__: nil,
        value: start,
        activity: times && activity,
        timezone: timezone,
        times: times
      })
    end
  end

  @doc ~s(Expires' fit: "Expired" with a date, and a date with the most days left that has a badge.)
  def expires_fit(timezone) do
    # Good through its day, so expired from the next.
    for day <- widest_days(),
        ends = Service.Convert.day_start(day, timezone),
        now <- [
          DateTime.add(ends, 2, :day),
          DateTime.add(ends, -BuildGroupRulePreview.expiring_days(), :day)
        ] do
      expires_cell(%{__changed__: nil, value: ends, now: now, timezone: timezone})
    end
  end

  @doc """
  Hours' fit: the longest of `minutes`, as Format.duration/1 writes them. Pass every row's
  minutes before the tiles, the search, and the pages.
  """
  def hours_fit(minutes) do
    minutes
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&Format.duration/1)
    |> Enum.uniq()
    |> Enum.sort_by(&(-String.length(&1)))
    |> Enum.take(3)
  end

  @doc ~s(Last attended's fit: "Yesterday", "44 days ago", "18 months ago", and "Never".)
  def last_attended_fit do
    now = ~U[2026-09-28 12:00:00Z]

    Enum.map([1, 44, 548, nil], fn
      nil -> "Never"
      days -> now |> DateTime.add(-days, :day) |> Format.days_ago(now, "Etc/UTC")
    end)
  end

  defp widest_days, do: for(month <- 1..12, do: Date.new!(2026, month, 28))
end

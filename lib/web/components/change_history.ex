defmodule Web.Components.ChangeHistory do
  use Web, :function_component

  import Service.Convert, only: [local_date: 2]
  import Web.Components.Table

  alias App.ViewData.ChangeHistory

  @doc """
  A member's, an activity's, or an equipment item's history, from
  `App.ViewData.ChangeHistory`: SAR Duty's own changes to D4H, and changes the refresh
  saw in D4H. `since` is the month SAR Duty started keeping the page's history.
  """
  attr :id, :string, required: true
  attr :entries, :list, required: true
  attr :timezone, :string, required: true
  attr :since, :string, default: "October 2026"

  def change_history(assigns) do
    ~H"""
    <.row_count count={length(@entries)} noun="changes" id={"#{@id}-count"} />
    <.table
      :if={@entries != []}
      id={@id}
      rows={@entries}
      row_id={&"#{@id}-#{&1.id}"}
      class="table-striped table-stack"
    >
      <:col :let={entry} label="When" class="w-px whitespace-nowrap">
        {when_text(entry, @timezone)}
      </:col>
      <:col :let={entry} label="Change">
        {entry.text}
        <div :if={entry[:reason]} class="text-text-muted">{entry.reason}</div>
      </:col>
      <:col :let={entry} label="By">
        {by_text(entry)}
      </:col>
    </.table>
    <p :if={@entries == []} id={"#{@id}-empty"}>
      No changes yet. SAR Duty started keeping history in {@since}.
    </p>
    """
  end

  # D4H doesn't say when a change was made, only that a refresh saw it.
  defp when_text(%{by: :d4h, seen_after: %DateTime{} = after_at, at: at}, tz) do
    if same_day?(after_at, at, tz),
      do:
        "#{Service.Format.month_day_time(after_at, tz)} to #{Service.Format.time_short(at, tz)}",
      else:
        "#{Service.Format.month_day_time(after_at, tz)} to #{Service.Format.month_day_time(at, tz)}"
  end

  defp when_text(%{at: at}, tz), do: Service.Format.month_day_time(at, tz)

  defp same_day?(a, b, tz), do: local_date(a, tz) == local_date(b, tz)

  defp by_text(%{by: :d4h}), do: "Someone outside SAR Duty"
  defp by_text(%{by: :team_admin, applied_by: nil}), do: "A team admin in SAR Duty"
  defp by_text(%{by: :team_admin, applied_by: email}), do: "#{email} in SAR Duty"
  defp by_text(%{by: :sar_duty, source: nil}), do: "SAR Duty"

  defp by_text(%{by: :sar_duty, source: source, applied_by: applied_by}) do
    from = "SAR Duty (#{ChangeHistory.source_label(source)})"
    if applied_by, do: "#{from}, sent by #{applied_by}", else: from
  end
end

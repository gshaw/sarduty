defmodule Web.SafetyReportText do
  @moduledoc """
  The words for safety reports (#841), so the member's views and the team admin's say the
  same thing.
  """

  use Phoenix.Component

  import Web.Components.Core, only: [badge: 1, input: 1]

  alias Service.Format

  attr :report, :map, required: true
  attr :id, :string, default: nil

  @doc "Waiting or Declined; nothing for an accepted report."
  def status_badge(assigns) do
    ~H"""
    <.badge :if={@report.status == :waiting} id={@id}>Waiting</.badge>
    <.badge :if={@report.status == :declined} id={@id} kind={:warning}>Declined</.badge>
    """
  end

  @doc ~s(Why a team admin declined it, as "Declined Oct 23, 2026: “…”".)
  def declined(report, timezone),
    do: "Declined #{Format.date_short(report.decided_at, timezone)}: “#{report.decline_reason}”"

  attr :checked, :boolean, required: true

  @doc """
  The box a team admin selects to accept their own report (#697), as for chores and
  certificates. Accept stays off until it is selected.
  """
  def own_box(assigns) do
    ~H"""
    <.input
      type="checkbox"
      id="accept-own"
      name="own"
      value={@checked}
      label="Accept my own report"
    >
      I know another team admin should accept the reports I write. I'm making an exception.
    </.input>
    """
  end

  @doc "The flash when a team admin's own report goes to accept without the box checked."
  def own_refused, do: "Select Accept my own report to accept yours."
end

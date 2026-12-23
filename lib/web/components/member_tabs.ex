defmodule Web.Components.MemberTabs do
  use Web, :function_component

  @tabs ~w(qualifications groups chores equipment standing card fields history)

  @doc """
  The member's page at `tab`, by its name in an address, for a page that goes back to the
  tab it was opened from. Attendance for any other name.
  """
  def path(team, member, tab) when tab in @tabs,
    do: ~p"/teams/#{team}/members/#{member}" <> "/" <> tab

  def path(team, member, _attendance), do: ~p"/teams/#{team}/members/#{member}"

  attr :member, :map, required: true

  attr :equipment, :list,
    default: [],
    doc: "the items the member holds, from load_sidebar/1; Equipment shows when there are any"

  attr :active_tab, :atom,
    required: true,
    values: [
      :attendance,
      :qualifications,
      :groups,
      :chores,
      :equipment,
      :standing,
      :card,
      :fields,
      :history
    ]

  attr :fields?, :boolean,
    default: false,
    doc: "whether the team copies member fields; Fields shows when it does"

  attr :team_admin?, :boolean,
    default: false,
    doc: "adds Standing, ID card, Fields, and History"

  attr :photo_waiting?, :boolean,
    default: false,
    doc: "from load_sidebar/1: a photo the member added waits for a check, which ID card counts"

  # Chores shows on a team with chores on (#1102), to members too, with only the accepted
  # ones, and Equipment too (#1250), as Equipment's Where lists the same items. Standing,
  # ID card, Fields, and History are team admins' own records (#440, #681). A member sees
  # their own fields on Your membership. ID card counts the photo the member added that
  # waits for a check (#1029), so it shows from every tab.
  def member_tabs(assigns) do
    ~H"""
    <.tabs label="Member">
      <:tab
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}"}
        current={@active_tab == :attendance}
      >
        Attendance
      </:tab>
      <:tab
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/qualifications"}
        current={@active_tab == :qualifications}
      >
        Qualifications
      </:tab>
      <:tab
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/groups"}
        current={@active_tab == :groups}
      >
        Groups
      </:tab>
      <:tab
        :if={App.Model.Team.chores?(@member.team)}
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/chores"}
        current={@active_tab == :chores}
      >
        Chores
      </:tab>
      <:tab
        :if={@equipment != [] or @active_tab == :equipment}
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/equipment"}
        current={@active_tab == :equipment}
      >
        Equipment
      </:tab>
      <:tab
        :if={@team_admin?}
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/standing"}
        current={@active_tab == :standing}
      >
        Standing
      </:tab>
      <:tab
        :if={@team_admin?}
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/card"}
        current={@active_tab == :card}
      >
        ID card<.badge :if={@photo_waiting?} id="card-tab-count" kind={:warning}>
          1<span class="sr-only"> photo waiting</span>
        </.badge>
      </:tab>
      <:tab
        :if={@team_admin? and (@fields? or @active_tab == :fields)}
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/fields"}
        current={@active_tab == :fields}
      >
        Fields
      </:tab>
      <:tab
        :if={@team_admin?}
        navigate={~p"/teams/#{@member.team}/members/#{@member.id}/history"}
        current={@active_tab == :history}
      >
        History
      </:tab>
    </.tabs>
    """
  end
end

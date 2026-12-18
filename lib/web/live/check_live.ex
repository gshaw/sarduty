defmodule Web.CheckLive do
  use Web, {:live_view_app_layout, access: :team}

  alias App.Model.Check
  alias App.Model.EquipmentItem
  alias App.Model.Team
  alias Service.Format
  alias Web.CheckText

  # One check as it was saved (#407), for everyone on the team: its readings, then each
  # heading and line with its answer, and for a Problem what's wrong, whether it took the
  # item out of service, and where its problem stands now. See docs/checklists.md.
  def mount(%{"id" => id, "check_id" => check_id}, _session, socket) do
    team = socket.assigns.current_team
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)
    item = EquipmentItem.find!(team, id)
    check = Check.find!(item, check_id)

    title =
      "#{check.checklist_name} on #{Format.date_short(check.inserted_at, team.timezone)}"

    {:ok, assign(socket, page_title: title, item: item, check: check)}
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={@team_admin? && ~p"/teams/#{@current_team}/equipment"} />
      <:item label={@item.title} path={~p"/teams/#{@current_team}/equipment/#{@item.id}"} />
      <:item label="Checks" path={~p"/teams/#{@current_team}/equipment/#{@item.id}/checks"} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p :if={@check.member} id="check-member" class="lead">{@check.member.name}</p>

    <dl :if={@check.readings != []} id="check-readings" class="mb-8">
      <div :for={%{"name" => name, "value" => value} <- @check.readings}>
        <dt>{name}</dt>
        <dd>{CheckText.reading(value)}</dd>
      </div>
    </dl>

    <ul id="check-answers">
      <li
        :for={answer <- @check.answers}
        id={"check-answer-#{answer.position}"}
        class={if answer.heading, do: "mt-6", else: "py-1"}
      >
        <h2 :if={answer.heading} class="subheading">{answer.text}</h2>
        <div :if={!answer.heading}>
          <span>{answer.text}</span>
          <strong class="ml-2">{CheckText.answer(answer, @current_team)}</strong>
          <span
            :if={label = CheckText.label(answer)}
            id={"check-answer-#{answer.position}-label"}
            class="block"
          >
            {label}
          </span>
          <span :if={answer.note} class="block">{answer.note}</span>
          <span :if={answer.out_of_service} id={"check-answer-#{answer.position}-out"} class="block">
            {CheckText.out_of_service(@check, @item)}
          </span>
          <span :if={answer.equipment_problem} class="hint block">
            {CheckText.problem_state(answer.equipment_problem, @item, @current_team.timezone)}
          </span>
        </div>
      </li>
    </ul>
    """
  end
end

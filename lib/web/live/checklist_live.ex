defmodule Web.ChecklistLive do
  use Web, :live_view_app_layout

  alias App.Adapter.D4H
  alias App.Model.Checklist
  alias App.Model.Team
  alias App.Operation.SaveChecklist
  alias App.ViewData.CheckDue
  alias Service.Format
  alias Web.CheckText

  # One checklist (#407), for team admins: its lines under their headings, its readings,
  # and the items it covers, each with its Next due. Members read a checklist on the run
  # page. See docs/checklists.md.
  def mount(%{"id" => id}, _session, socket) do
    team = socket.assigns.current_team
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)
    checklist = Checklist.find!(team, id)
    now = DateTime.utc_now()
    due = team |> CheckDue.load([checklist], now) |> Map.fetch!(checklist.id)

    socket
    |> assign(
      page_title: checklist.name,
      checklist: checklist,
      items: Enum.map(due.items, & &1.item),
      due: due,
      today: Service.Period.today(now, team.timezone)
    )
    |> then(&{:ok, &1})
  end

  def handle_event("delete", _params, socket) do
    %{current_team: team, checklist: checklist} = socket.assigns
    :ok = SaveChecklist.delete(checklist)

    {:noreply,
     socket
     |> put_flash(:info, "Deleted #{checklist.name}.")
     |> push_navigate(to: ~p"/teams/#{team}/checks")}
  end

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Checks" path={~p"/teams/#{@current_team}/checks"} />
      <:item label={@checklist.name} />
    </.breadcrumbs>
    <h1 class="title">{@checklist.name}</h1>

    <div class="content-wrapper">
      <aside class="content-1/3">
        <dl id="checklist-details">
          <dt>How often</dt>
          <dd id="checklist-how-often">{Checklist.how_often_label(@checklist.how_often)}</dd>
          <dt>Who</dt>
          <dd id="checklist-who">{Checklist.who(@checklist)}</dd>
          <dt>Covers</dt>
          <dd id="checklist-covers">
            {CheckText.covers(@items)}
            <span :if={also = CheckText.covers_also(@checklist)} class="hint block">{also}</span>
          </dd>
        </dl>
        <dl>
          <dt>Actions</dt>
          <dd>
            <ul id="checklist-actions" class="action-list">
              <li>
                <.a
                  id="checklist-edit"
                  navigate={~p"/teams/#{@current_team}/checks/#{@checklist.id}/edit"}
                >Change checklist</.a>
              </li>
              <li>
                <.a
                  id="checklist-delete"
                  href="#"
                  phx-click="delete"
                  phx-disable-with="Deleting…"
                  data-confirm={"Delete #{@checklist.name}? Its checks and problems stay on their items."}
                  data-confirm-button="Delete checklist"
                >Delete checklist</.a>
              </li>
            </ul>
          </dd>
        </dl>
      </aside>
      <main class="content-2/3">
        <section id="checklist-lines">
          <h2 class="heading">Lines</h2>
          <p :if={@checklist.contents} id="checklist-contents">
            First, what {D4H.service_name(@current_team)} says is directly inside each item, answered Here or Missing.
          </p>
          <div :for={{{heading, lines}, i} <- Enum.with_index(Checklist.sections(@checklist))}>
            <h3 :if={heading} id={"checklist-heading-#{i}"} class="subheading mt-4">{heading}</h3>
            <ul class="list-disc pl-6">
              <li :for={line <- lines}>{line}</li>
            </ul>
          </div>
        </section>

        <section :if={@checklist.readings != []} id="checklist-readings" class="mt-8">
          <h2 class="heading">Readings</h2>
          <ul class="list-disc pl-6">
            <li :for={reading <- @checklist.readings}>{reading}</li>
          </ul>
        </section>

        <section id="checklist-items" class="mt-8">
          <h2 class="heading">Items</h2>
          <p :if={@due.items == []} class="hint">No items</p>
          <.row_count count={length(@due.items)} noun="items" />
          <.table
            :if={@due.items != []}
            id="checklist-items-table"
            rows={@due.items}
            row_id={&"checklist-item-#{&1.item.id}"}
            class="table-striped table-stack"
          >
            <:col :let={row} label="Item" class="stack-title">
              <.item_cell item={row.item} team={@current_team} />
            </:col>
            <:col :let={row} label="Next due" class="w-1/3">
              {if row.due,
                do: Format.next_due(row.due, @today),
                else: Checklist.how_often_label(@checklist.how_often)}
            </:col>
          </.table>
        </section>
      </main>
    </div>
    """
  end
end

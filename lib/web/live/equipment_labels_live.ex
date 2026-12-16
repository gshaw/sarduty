defmodule Web.EquipmentLabelsLive do
  use Web, :live_view_app_layout

  alias App.Model.EquipmentLabel
  alias App.Model.EquipmentLabelRun
  alias App.Model.Member
  alias App.Operation.ReserveLabels
  alias App.ViewModel.EquipmentLabelsFormViewModel
  alias Service.Format

  # On D4H and Records teams alike, since a label only becomes an item's barcode.
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Print labels") |> load()}
  end

  defp load(socket) do
    team = socket.assigns.current_team
    runs = EquipmentLabelRun.get_all(team)
    taken = EquipmentLabel.taken_keys(team.id)
    form = ReserveLabels.suggest(team, List.first(runs), taken)

    socket
    |> assign(
      runs: runs,
      on_items: EquipmentLabelRun.on_items_counts(team),
      printed_by: printed_by(runs, team),
      taken: taken
    )
    |> assign_form(EquipmentLabelsFormViewModel.changeset(form))
  end

  defp printed_by(runs, team) do
    now = DateTime.utc_now()

    names =
      runs
      |> Enum.map(& &1.user)
      |> Enum.uniq()
      |> Map.new(&{&1, Member.name_for_user(team, &1, now)})

    Map.new(runs, &{&1.id, names[&1.user]})
  end

  def handle_event("change", %{"form" => params}, socket) do
    changeset =
      %EquipmentLabelsFormViewModel{}
      |> EquipmentLabelsFormViewModel.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("print", %{"form" => params}, socket) do
    %{current_team: team, current_user: user} = socket.assigns

    case ReserveLabels.call(team, user, params, DateTime.utc_now()) do
      {:ok, run} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:info, "Reserved #{range(EquipmentLabelRun.codes(run))}.")
         |> push_event("download", %{url: pdf_path(team, run)})}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp assign_form(socket, changeset) do
    socket
    |> assign(form: to_form(changeset, as: "form"))
    |> assign(preview: preview(changeset, socket.assigns.taken))
  end

  defp preview(changeset, taken) do
    case Ecto.Changeset.apply_action(changeset, :insert) do
      {:ok, form} ->
        codes =
          ReserveLabels.codes(form.prefix, form.first_number, ReserveLabels.per_sheet(), taken)

        %{codes: codes, skipped: skipped(form, codes)}

      {:error, _changeset} ->
        nil
    end
  end

  defp skipped(form, codes) do
    last = codes |> List.last() |> String.replace_prefix(form.prefix, "") |> String.to_integer()
    last - String.to_integer(form.first_number) + 1 - length(codes)
  end

  defp range(codes), do: "#{List.first(codes)} to #{List.last(codes)}"

  defp pdf_path(team, run), do: ~p"/teams/#{team}/equipment/labels/#{run.id}/pdf"

  def render(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={~p"/teams/#{@current_team}/equipment"} />
      <:item label="Print labels" />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p class="lead measure">
      A label for each item's barcode: its code as a QR code and in large text, for a phone or scanner to read. Printed codes stay the team's until an item has them.
    </p>

    <.form for={@form} id="labels-form" phx-change="change" phx-submit="print" class="measure">
      <div class="grid md:grid-cols-2 gap-x-6">
        <.input field={@form[:prefix]} label="Prefix" autocomplete="off">
          Sets these apart from codes already on your gear.
        </.input>
        <.input
          field={@form[:first_number]}
          label="First number"
          inputmode="numeric"
          autocomplete="off"
        >
          Leading zeros stay: 0101 prints 0101 on.
        </.input>
      </div>

      <section :if={@preview} id="labels-preview" class="mb-6">
        <p id="labels-range">
          {range(@preview.codes)} · {Format.count(1, one: "%d sheet", many: "%d sheets")}
        </p>
        <p :if={@preview.skipped > 0} id="labels-skipped" class="hint">
          Skips {Format.count(@preview.skipped, one: "%d code", many: "%d codes")} already used or reserved.
        </p>
        <div class="labels-preview mt-3">
          <.item_label
            :for={code <- Enum.take(@preview.codes, 3)}
            code={code}
            team={@current_team.name}
          />
        </div>
      </section>

      <p class="hint">
        Print at actual size on Avery 5160, or any Letter sheet of 30 labels 1 × 2⅝ in. For gear that lives in a truck, Avery 5520 is weatherproof.
      </p>
      <.form_actions>
        <.button id="labels-print" variant={:primary}>
          Print {ReserveLabels.per_sheet()} labels
        </.button>
      </.form_actions>
    </.form>

    <section :if={@runs != []} id="label-runs" class="mt-12">
      <h2 class="heading">Printed</h2>
      <.row_count count={length(@runs)} noun="sheets" id="label-runs-count" />
      <.table id="label-runs-table" rows={@runs} row_id={&"label-run-#{&1.id}"}>
        <:col :let={run} label="Labels">{run |> EquipmentLabelRun.codes() |> range()}</:col>
        <:col :let={run} label="Date" class="w-px whitespace-nowrap">
          <.date_cell value={run.inserted_at} timezone={@current_team.timezone} />
        </:col>
        <:col :let={run} label="Printed by">{@printed_by[run.id]}</:col>
        <:col :let={run} label="On items" class="w-px whitespace-nowrap">
          {Format.number(Map.get(@on_items, run.id, 0))} of {Format.number(length(run.labels))}
        </:col>
        <:col :let={run} label="" align="right">
          <.button id={"label-run-download-#{run.id}"} size={:sm} href={pdf_path(@current_team, run)}>
            Download again
          </.button>
        </:col>
      </.table>
    </section>
    """
  end

  attr :code, :string, required: true
  attr :team, :string, required: true

  defp item_label(assigns) do
    ~H"""
    <div class="item-label">
      {Phoenix.HTML.raw(@code |> EQRCode.encode() |> EQRCode.svg(viewbox: true))}
      <div>
        <div class="item-label-code">{@code}</div>
        <div class="item-label-team">{@team}</div>
      </div>
    </div>
    """
  end
end

defmodule Web.Components.EquipmentBatch do
  @moduledoc """
  The pieces an equipment batch's pages share (#1224): the path to where the next item
  goes, a draft's photos, what to do with a barcode that's in use, and the scanner with
  its typed stand-in. Their CSS is assets/css/components/equipment_batch.css.
  """
  use Web, :function_component

  import Web.Components.A
  import Web.Components.Scanner

  alias App.Adapter.D4H
  alias App.Model.EquipmentItem
  alias App.ViewData.EquipmentBatchTree
  alias App.ViewData.EquipmentList
  alias Service.Format
  alias Web.BatchPages

  attr :team, :map, required: true
  attr :tree, :map, required: true, doc: "App.ViewData.EquipmentBatchTree"
  attr :place, :any, required: true

  attr :to, :boolean,
    default: false,
    doc: "whether the path ends at the place, as on a form adding to it, or above it"

  @doc """
  The way to a place, each step a link back to it. Where the batch's first item is stays
  in words: it's outside the batch.
  """
  def batch_path(assigns) do
    # One whose place is gone has no path until it's moved.
    chain = with {:ok, chain} <- EquipmentBatchTree.chain(assigns.tree, assigns.place), do: chain
    chain = if chain == :error, do: [], else: chain
    chain = if assigns.to, do: chain, else: Enum.drop(chain, -1)
    outer = if assigns.tree.start_item, do: assigns.tree.outer
    assigns = assign(assigns, chain: chain, outer: outer)

    ~H"""
    <ol :if={@chain != [] or @outer} id="batch-path" class="breadcrumbs" aria-label="Where it is">
      <li :if={@outer}>
        <.icon name="map-pin" size={:sm} class="breadcrumb-separator" /><span>{@outer}</span>
      </li>
      <li :for={{step, index} <- Enum.with_index(@chain)}>
        <.icon
          name={if index == 0 and !@outer, do: "map-pin", else: "chevron-right"}
          size={:sm}
          class="breadcrumb-separator"
        />
        <.a kind={:custom} navigate={BatchPages.place_path(@team, @tree, step)}>{EquipmentBatchTree.title(
          @tree,
          step
        )}</.a>
      </li>
    </ol>
    """
  end

  attr :team, :map, required: true
  attr :photo, :any, required: true, doc: "an EquipmentBatchPhoto, or nil for nothing"
  attr :of, :string, required: true, doc: "the item's name, for the alt text"
  attr :size, :atom, default: :md, values: [:sm, :md, :lg]
  attr :link, :boolean, default: false, doc: "opens the photo at its full size"

  @doc "A draft's photo, or what's happening to it while no one can see it."
  def batch_photo(%{photo: %{state: :ready}} = assigns) do
    ~H"""
    <a
      :if={@link}
      href={BatchPages.photo_path(@team, @photo, :show)}
      target="_blank"
      rel="noopener"
      class={["batch-photo", "batch-photo-#{@size}"]}
    >
      <img src={BatchPages.photo_path(@team, @photo)} alt={"Photo of #{@of}"} />
    </a>
    <span :if={!@link} class={["batch-photo", "batch-photo-#{@size}"]}>
      <img src={BatchPages.photo_path(@team, @photo)} alt={"Photo of #{@of}"} />
    </span>
    """
  end

  def batch_photo(%{photo: %{state: :checking}} = assigns) do
    ~H"""
    <.busy_photo class={["batch-photo", "batch-photo-#{@size}"]} title="Checking for viruses" />
    """
  end

  def batch_photo(%{photo: %{state: :refused}} = assigns) do
    ~H"""
    <span class={["batch-photo", "batch-photo-#{@size}"]} title="Not kept">
      <.icon name="triangle-alert" />
    </span>
    """
  end

  def batch_photo(assigns), do: ~H""

  @doc "The first of a draft's photos that can be seen, and not yet with the service."
  def picture(%{photos: photos}),
    do: Enum.find(photos, &(&1.state == :ready and &1.outcome != :added))

  attr :id, :string, default: "batch-scanner"
  attr :label, :string, required: true, doc: "the start button, such as Scan a label"
  attr :typing?, :boolean, required: true
  attr :scan_failed, :boolean, default: false
  attr :each_once, :boolean, default: false, doc: "keeps scanning, each code once"
  attr :code_label, :string, default: "Code"

  slot :actions, doc: "buttons after Type code"

  @doc """
  The camera, with Type code for a label it can't read or a device without one. A code
  read is the page's `scanned` event, a code typed its `typed`, and Type code `type`.
  """
  def code_reader(assigns) do
    ~H"""
    <div id={"#{@id}-box"} class="mb-6">
      <.qr_scanner
        :if={!@typing?}
        id={@id}
        label={@label}
        reader={:barcode}
        variant={:secondary}
        stop={false}
        data-autostart
        data-continuous={@each_once}
        data-each-once={@each_once}
      />
      <p :if={@scan_failed and !@typing?} id="scan-failed" class="text-danger-text mt-2">
        The camera did not start. Allow camera access, or type the code.
      </p>
      <form :if={@typing?} id="code-form" phx-submit="typed">
        <.input
          type="text"
          id="code"
          name="code"
          value=""
          label={@code_label}
          autocomplete="off"
          autocapitalize="characters"
          phx-mounted={JS.focus()}
        />
        <.button variant={:primary}>Use code</.button>
      </form>
      <div class="flex flex-wrap gap-2 mt-2">
        <.button id="type-code" type="button" phx-click="type">
          {if @typing?, do: "Use camera", else: "Type code"}
        </.button>
        {render_slot(@actions)}
      </div>
    </div>
    """
  end

  attr :team, :map, required: true
  attr :tree, :map, required: true
  attr :place, :any, required: true
  attr :conflict, :map, required: true, doc: "App.ViewData.EquipmentBatchScan.conflict/4"
  attr :cancel, :string, default: nil, doc: "where Cancel goes; without it, it's an event"

  @doc """
  What to do with a barcode something has: flag where the item was found, scan another
  label, or cancel. The page takes `flag`, `rescan`, and `cancel-conflict`.
  """
  def code_conflict(assigns) do
    ~H"""
    <section id="code-conflict" class="mb-6">
      <h1 class="title">Barcode in use</h1>
      <.banner id="code-conflict-banner" kind={:warning} title={conflict_title(@conflict)}>
        {conflict_text(@conflict, @tree, @place, @team)}
      </.banner>

      <div :if={@conflict.item} id="code-conflict-item" class="mb-6">
        <h2 class="subheading">{@conflict.item.title}</h2>
        <p :if={model = EquipmentItem.model_label(@conflict.item)}>{model}</p>
        <p :if={@conflict.item.serial} class="hint">Serial number {@conflict.item.serial}</p>
        <p :if={@conflict.item.status != "operational"} class="hint">
          {EquipmentItem.status_label(@conflict.item.status)}
        </p>
        <.a navigate={~p"/teams/#{@team}/equipment/#{@conflict.item.id}"}>View item</.a>
      </div>
      <p :if={@conflict.draft} id="code-conflict-draft" class="mb-6">
        <.a navigate={BatchPages.place_path(@team, @tree, {:draft, @conflict.draft.id})}>{@conflict.draft.title}</.a>
        has it, in this batch.
      </p>

      <h2 :if={@conflict.flag?} class="subheading">Is this {@conflict.item.title}?</h2>
      <div class="flex flex-col gap-2">
        <.button
          :if={@conflict.flag?}
          id="flag-location"
          variant={:primary}
          phx-click="flag"
          phx-disable-with="Flagging…"
        >
          Flag location
        </.button>
        <.button id="scan-another" phx-click="rescan">Scan another label</.button>
      </div>
      <p :if={@conflict.flag?} class="hint mt-2">
        A team admin finds out where {@conflict.item.title} belongs. Flagging it does not move it.
      </p>
      <p class="action">
        <.a :if={@cancel} id="cancel-conflict" navigate={@cancel}>Cancel</.a>
        <.a :if={!@cancel} id="cancel-conflict" href="#" phx-click="cancel-conflict">Cancel</.a>
      </p>
    </section>
    """
  end

  defp conflict_title(%{kind: :item, code: code, item: item}),
    do: "#{code} belongs to #{item.title}"

  defp conflict_title(%{kind: :draft}), do: "This barcode is already in use."
  defp conflict_title(%{kind: :many}), do: "More than 1 item uses this barcode."
  defp conflict_title(%{kind: :unreadable}), do: unreadable_text()

  @doc "What to say for a read that can't be a code."
  def unreadable_text, do: "SAR Duty can't read that code."

  defp conflict_text(%{kind: :item, item: item, flag?: true}, tree, place, team) do
    where = item |> EquipmentList.where_of() |> where_text()

    "#{D4H.service_name(team)} lists #{item.title} #{where}. " <>
      "You found it in #{EquipmentBatchTree.title(tree, place)}."
  end

  defp conflict_text(%{kind: :item, item: %{id: id}}, %{start_item: %{id: id}}, _place, _team),
    do: "It's where this batch starts. Scan another label."

  defp conflict_text(%{kind: :item, item: item}, tree, place, _team),
    do: "#{item.title} is in #{EquipmentBatchTree.title(tree, place)} already."

  defp conflict_text(_conflict, _tree, _place, _team), do: "Scan another label."

  defp where_text("With " <> holder), do: "with #{holder}"
  defp where_text("The team"), do: "with the team"
  defp where_text(where), do: "in #{where}"

  attr :id, :string, required: true
  attr :drafts, :integer, required: true
  attr :photos, :integer, required: true

  @doc ~s("8 new items · 4 photos".)
  def batch_counts(assigns) do
    ~H"""
    <span id={@id}>{items(@drafts, "%d new item")}<span :if={@photos > 0}> · {photos(@photos)}</span></span>
    """
  end

  @doc ~s("8 items", or with another `one`, "8 new items".)
  def items(count, one \\ "%d item"), do: Format.count(count, one: one, many: one <> "s")
  def photos(count), do: Format.count(count, one: "%d photo", many: "%d photos")
end

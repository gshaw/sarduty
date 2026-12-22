defmodule Web.Components.Core do
  @moduledoc """
  The components any page can use: flash, buttons, badges, form inputs, switches, and
  icons. The design system at /styles shows each one.
  """
  use Phoenix.Component

  use Gettext, backend: Web.Gettext

  alias Phoenix.LiveView.JS

  # The icons in assets/icons, so <.icon> and <.button icon> refuse any other name: a
  # written-out name when it compiles, a worked-out one when it renders.
  @icon_glob Path.expand("../../../assets/icons/*.svg", __DIR__)
  @icon_files @icon_glob |> Path.wildcard() |> Enum.sort()
  for file <- @icon_files, do: @external_resource(file)
  @icon_names Enum.map(@icon_files, &Path.basename(&1, ".svg"))

  # An icon bin/icons adds is no @external_resource yet, so ask mix to recompile when the
  # files change, or a running dev server keeps the old set. Only Mix calls it, never a
  # release.
  # credo:disable-for-next-line Credo.Check.RuntimeDirPath
  def __mix_recompile__?, do: @icon_glob |> Path.wildcard() |> Enum.sort() != @icon_files

  @doc """
  Renders a flash as a toast: a pill under the top bar, dark or light against the theme
  for a result, red for an error. A message's first sentence is its title and the rest
  its subtitle. A result fades after 6 seconds, or 10 with a subtitle (the Toast hook);
  an error stays until it is closed, replaced, or the page changes. See /styles/toast.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash kind={:info} title="SAR Duty has a new version">Reload this page.</.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    {head, sub} = split_message(Phoenix.Flash.get(assigns.flash, assigns.kind))
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    assigns =
      assign(assigns,
        head: head,
        sub: sub,
        seconds: fade_seconds(assigns.kind, assigns.inner_block, sub),
        dismiss: JS.push("lv:clear-flash", value: %{key: assigns.kind}) |> hide("##{assigns.id}")
      )

    ~H"""
    <div
      :if={@inner_block != [] or @head}
      id={@id}
      phx-hook="Toast"
      phx-click={@dismiss}
      data-dismiss={@dismiss}
      data-seconds={@seconds}
      role={if @kind == :error, do: "alert", else: "status"}
      class={["toast", @kind == :error && "toast-error"]}
      {@rest}
    >
      <.icon name={if @kind == :error, do: "circle-alert", else: "circle-check"} class="toast-icon" />
      <div :if={@inner_block != []} class="toast-body">
        <span :if={@title} class="toast-title">{@title}</span>
        <span class={if @title, do: "toast-sub", else: "toast-title"}>{render_slot(@inner_block)}</span>
      </div>
      <div :if={@inner_block == []} class="toast-body">
        <span class="toast-title">{@head}</span>
        <span :if={@sub} class="toast-sub">{@sub}</span>
      </div>
      <button type="button" class="toast-close" aria-label={gettext("Close")}>
        <.icon name="x" size={:sm} />
      </button>
    </div>
    """
  end

  # "D4H refused the key. Save a new one below." reads as a title and a subtitle.
  defp split_message(nil), do: {nil, nil}

  defp split_message(text) do
    case Regex.run(~r/\A(.+?\.)\s+(\S.*)\z/s, text) do
      [_, head, sub] -> {head, sub}
      nil -> {text, nil}
    end
  end

  # Results fade, long enough to read slowly; errors and the layout's own toasts stay.
  defp fade_seconds(:info, [], nil), do: 6
  defp fade_seconds(:info, [], _sub), do: 10
  defp fade_seconds(_kind, _inner_block, _sub), do: nil

  @doc """
  Renders a button, or a link styled as one when given `navigate` or `href`.

  A button whose event waits on email, D4H, Records, Wallet, Mapbox, or a PDF gets
  `phx-disable-with` naming the slow thing, like "Sending…": it disables the button and
  shows a spinner until the event answers. Web.SlowButtonTest fails without it. See
  /styles/button#slow.

  `icon` leads with an icon, such as `icon="rotate-ccw-square"`. The button draws it
  itself, so phx-disable-with, which puts back only the text, keeps it,
  and the spinner takes its place while it waits.

  ## Examples

      <.button variant={:success}>Save</.button>
      <.button variant={:danger} size={:sm} phx-click="delete">Delete</.button>
      <.button phx-click="email" phx-disable-with="Sending…">Email letter</.button>
      <.button icon="rotate-ccw-square" phx-click="rotate">Rotate left</.button>
      <.button navigate={~p"/login"}>Log in</.button>
      <.button patch={@back}>Cancel</.button>
  """
  attr :type, :string, default: nil

  attr :variant, :atom,
    default: :default,
    values: [:default, :primary, :secondary, :success, :danger, :link]

  attr :size, :atom, default: :md, values: [:sm, :md, :lg]
  attr :navigate, :string, default: nil

  attr :patch, :string,
    default: nil,
    doc: "the same LiveView at another path, such as a step's Cancel"

  attr :href, :string, default: nil
  attr :class, :string, default: nil
  attr :icon, :string, default: nil, values: [nil | @icon_names]

  attr :rest, :global,
    include: ~w(disabled form formaction formnovalidate formtarget name value method download)

  slot :inner_block, required: true

  def button(assigns) do
    assigns =
      assign(assigns, button_class: button_class(assigns), icon_style: icon_style(assigns))

    if assigns.navigate || assigns.patch || assigns.href do
      ~H"""
      <.link
        navigate={@navigate}
        patch={@patch}
        href={@href}
        class={@button_class}
        style={@icon_style}
        {@rest}
      >
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button
        type={@type}
        class={["phx-submit-loading:opacity-75", @button_class]}
        style={@icon_style}
        {@rest}
      >
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  defp button_class(%{variant: variant, size: size, class: class, icon: icon}) do
    [
      "btn",
      variant != :default && "btn-#{variant}",
      size != :md && "btn-#{size}",
      icon && "btn-icon",
      class
    ]
  end

  # The icon's variable, from assets/vendor/icons.js. btn.css sizes it to the button.
  defp icon_style(%{icon: nil}), do: nil
  defp icon_style(%{icon: icon}), do: "--btn-icon: var(--icon-#{icon})"

  attr :class, :string, default: nil
  slot :inner_block, required: true
  slot :trailing

  # The buttons wrap onto a new line when they don't fit, so a row never runs off a phone.
  def form_actions(assigns) do
    ~H"""
    <div class={["form-actions flex flex-wrap", @class]}>
      <div class="flex flex-wrap gap-2 grow">
        {render_slot(@inner_block)}
      </div>
      <div :if={@trailing != []} class="flex flex-wrap gap-2">
        {render_slot(@trailing)}
      </div>
    </div>
    """
  end

  @doc """
  The filters above a list. Changing one sends `change`, and so does Enter in a
  text box: without phx-submit the browser posts the form itself and gets a 404 (#333).
  """
  attr :for, :any, required: true
  attr :id, :string, required: true
  attr :class, :string, default: "filter-form"
  attr :rest, :global
  slot :inner_block, required: true

  def filter_form(assigns) do
    ~H"""
    <.form for={@for} id={@id} phx-change="change" phx-submit="change" class={@class} {@rest}>
      {render_slot(@inner_block)}
    </.form>
    """
  end

  @doc """
  Renders a badge.

  ## Examples

      <.badge>Draft</.badge>
      <.badge kind={:incident} title="Activity kind">Incident</.badge>
  """
  attr :kind, :atom,
    default: :default,
    values: [
      :default,
      :primary,
      :secondary,
      :success,
      :warning,
      :danger,
      :incident,
      :exercise,
      :event,
      :chores,
      :outline
    ]

  attr :rest, :global
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span class={["badge", @kind != :default && "badge-#{@kind}"]} {@rest}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :class, :string, default: nil
  attr :rest, :global
  slot :inner_block

  def spinner(assigns) do
    ~H"""
    <span class={["spinner-text", @class]} {@rest}>
      <span class="spinner" aria-hidden="true"></span>
      <span :if={@inner_block != []}>{render_slot(@inner_block)}</span>
    </span>
    """
  end

  @doc """
  A photo something slow is happening to, faded, with a spinner over it that names
  the slow thing: "Cleaning up…". `entry` is an upload's entry, which the browser draws
  before it is sent; `src` is a photo the page has. With neither, or a photo the browser
  cannot draw, the square is plain. A `:thumb` keeps the photo's shape and shows the
  spinner alone. /styles/spinner shows it.
  """
  attr :entry, :any, default: nil
  attr :src, :string, default: nil
  attr :size, :atom, values: [:square, :thumb], default: :square
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block

  def busy_photo(assigns) do
    ~H"""
    <div class={["busy-photo", @size == :thumb && "is-thumb", @class]} {@rest}>
      <.live_img_preview :if={@entry} entry={@entry} alt="" data-hide-on-error />
      <img :if={!@entry and @src} src={@src} alt="" />
      <.spinner :if={@inner_block != []} class="busy-photo-status">
        {render_slot(@inner_block)}
      </.spinner>
      <.spinner :if={@inner_block == []} class="busy-photo-status" />
    </div>
    """
  end

  slot :inner_block, required: true

  def hint(assigns) do
    ~H"""
    <div class="hint block mb-2">
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Renders a label.
  """
  attr :for, :string, default: nil
  slot :inner_block, required: true

  def label(assigns) do
    ~H"""
    <label for={@for} class="label block mb-1">
      {render_slot(@inner_block)}
    </label>
    """
  end

  @doc """
  Renders an error message: what to fix, in bold red, above the input.
  """
  attr :rest, :global
  slot :inner_block, required: true

  def error(assigns) do
    ~H"""
    <div class="mb-2 font-bold text-danger-text" {@rest}>
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc ~S"""
  Renders tabs: links to sibling pages, each with its own URL. Mark the page you're on
  with `current`, which sets `aria-current="page"`.

  ## Examples

      <.tabs label="Member">
        <:tab navigate={~p"/teams/#{@team}/members/#{@member.id}"} current>Attendance</:tab>
        <:tab navigate={~p"/teams/#{@team}/members/#{@member.id}/groups"}>Groups</:tab>
      </.tabs>
  """
  attr :label, :string, required: true, doc: "the aria-label of the nav"

  slot :tab, required: true do
    attr :navigate, :string, required: true
    attr :current, :boolean
  end

  def tabs(assigns) do
    ~H"""
    <nav class="tabs" aria-label={@label}>
      <.link :for={tab <- @tab} navigate={tab.navigate} aria-current={tab[:current] && "page"}>
        {render_slot(tab)}
      </.link>
    </nav>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * `type="select"` is one answer from a list. Up to 12 options it is a `<select>`;
      past that it draws the combobox by itself (`long_list?/1`), so a list that grows
      with a team's records never needs a decision. See /styles/forms#select

    * `type="combobox"` is always the select you type into, for what a select can't do:
      a box that starts empty to find something to add, `free_text`, or hints. See
      `combobox/1`

    * `type="radios"` is one answer from a few choices, all in view, with `options` as
      `{label, value}` or `{label, value, hint}`, and `{label, value, hint, disabled: true}`
      for a choice that can't be picked now, its hint saying why

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information.

  ## Examples

      <.input field={@form[:email]} type="email" />
      <.input name="my-input" errors={["oh no!"]} />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color combobox date datetime-local email file hidden month number password
               radio radios range rich_text search select tel text textarea time url week)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :class, :any, default: nil
  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"

  attr :options, :list,
    doc:
      "a select's options for options_for_select/2; radios' {label, value}, {label, value, hint}, or {label, value, hint, disabled: true}"

  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"

  attr :clearable, :boolean,
    default: false,
    doc: "for a combobox: lists the prompt first, so picking it empties the value"

  attr :rest, :global,
    include: ~w(accept autocomplete capture cols disabled form list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  attr :field_class, :any,
    default: nil,
    doc: "added to the field's wrapper, such as `field-missing` (#705)"

  attr :free_text, :boolean,
    default: false,
    doc: "for a combobox: sends the typed text, with the options as suggestions"

  attr :keyboard, :boolean,
    default: true,
    doc: "for a combobox: false keeps a phone's keyboard closed, for a short list to read"

  attr :keep_pick, :boolean,
    default: false,
    doc: "for a combobox: it stands in for a select, so typing never drops the pick"

  slot :inner_block
  slot :below, doc: "under the box, such as what a time box read, or buttons that fill it"
  slot :label_end, doc: "after the label's text, such as a badge"

  slot :beside,
    doc: "radios: a field on the line of the choice whose `value` it names, such as a group box" do
    attr :value, :string, required: true
  end

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    # Only show errors for fields the user has typed in, or after a failed save, as the
    # error summary does. A form sends nothing for radios none of which is checked, so
    # used_input?/1 alone never marks them.
    errors = if used_input?(field) or saved?(field.form), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  # A time to the minute, as the browser's time box shows it, not "19:00:00".
  def input(%{type: "time", value: %Time{} = time} = assigns),
    do: assigns |> assign(value: Calendar.strftime(time, "%H:%M")) |> input()

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class={["flex gap-3 items-start", @label && "mb-4", @errors != [] && "field-error"]}>
      <input type="hidden" name={@name} value="false" />
      <input
        type="checkbox"
        id={@id}
        name={@name}
        value="true"
        checked={@checked}
        class={@class}
        {@rest}
      />
      <div :if={@label}>
        <label for={@id} class="block cursor-pointer">{@label}</label>
        <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
        <.error :for={message <- @errors}>{message}</.error>
      </div>
    </div>
    """
  end

  # One answer, every choice in view. Options are {label, value}, or {label, value, hint}
  # for a line under the choice saying what it covers. The first radio has the field's id,
  # so the error summary's link lands on it. See /styles/forms.
  def input(%{type: "radios"} = assigns) do
    assigns = assign(assigns, :choices, Enum.with_index(assigns.options, &radio_choice/2))

    ~H"""
    <fieldset id={"#{@id}-choices"} class={["mb-6", @errors != [] && "field-error"]}>
      <legend class="label mb-1">{@label}</legend>
      <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
      <.error :for={msg <- @errors}>{msg}</.error>
      <%= for {label, value, hint, disabled?, i} <- @choices do %>
        <% beside = Enum.filter(@beside, &(to_string(&1.value) == to_string(value))) %>
        <label :if={beside == []} class={["choice", hint && "mb-3"]}>
          <.radio_input
            id={@id}
            name={@name}
            value={value}
            i={i}
            picked={@value}
            disabled?={disabled?}
            rest={@rest}
          />
          <span>
            {label}
            <span :if={hint} class="hint block">{hint}</span>
          </span>
        </label>
        <%!-- A field beside the label sits outside it: a label holds one control. --%>
        <div :if={beside != []} class={["choice-beside", hint && "mb-3"]}>
          <div class="choice-beside-line">
            <label class="choice">
              <.radio_input
                id={@id}
                name={@name}
                value={value}
                i={i}
                picked={@value}
                disabled?={disabled?}
                rest={@rest}
              />
              <span>{label}</span>
            </label>
            {render_slot(beside)}
          </div>
          <span :if={hint} class="hint block">{hint}</span>
        </div>
      <% end %>
    </fieldset>
    """
  end

  def input(%{type: "select"} = assigns) do
    if long_list?(assigns.options) and not assigns.multiple,
      do: assigns |> as_combobox() |> input(),
      else: select(assigns)
  end

  def input(%{type: "combobox"} = assigns) do
    ~H"""
    <div class={["mb-6", @errors != [] && "field-error", @field_class]}>
      <.label :if={@label != nil} for={@id}>{@label}{render_slot(@label_end)}</.label>
      <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
      <.error :for={msg <- @errors}>{msg}</.error>
      <.combobox
        id={@id}
        name={@name}
        value={@value}
        options={@options}
        prompt={@prompt}
        clearable={@clearable}
        free_text={@free_text}
        keyboard={@keyboard}
        keep_pick={@keep_pick}
        class={[@errors != [] && "is-invalid", @class]}
        {@rest}
      />
      {render_slot(@below)}
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class={["mb-6", @errors != [] && "field-error", @field_class]}>
      <.label :if={@label != nil} for={@id}>{@label}{render_slot(@label_end)}</.label>
      <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
      <.error :for={msg <- @errors}>{msg}</.error>
      <textarea
        id={@id}
        name={@name}
        class={[@errors != [] && "is-invalid", @class]}
        {@rest}
      ><%= Phoenix.HTML.Form.normalize_value("textarea", @value) %></textarea>
    </div>
    """
  end

  # Text with bold, italics, links, and lists, saved as HTML (#599). Trix draws the editor
  # from the hidden input; LiveView leaves it alone. The link box opens under the selected
  # text; its inputs stay disabled, so the form never sends them, until Trix opens it. See
  # /styles/rich-text.
  def input(%{type: "rich_text"} = assigns) do
    ~H"""
    <div class={["mb-6", @errors != [] && "field-error"]}>
      <.label :if={@label != nil} for={"#{@id}-editor"}>{@label}</.label>
      <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
      <.error :for={msg <- @errors}>{msg}</.error>
      <div
        id={"#{@id}-rich-text"}
        class={["rich-text", @errors != [] && "is-invalid", @class]}
        phx-hook="RichText"
        phx-update="ignore"
      >
        <input type="hidden" id={@id} name={@name} value={@value} />
        <trix-toolbar id={"#{@id}-toolbar"} class="rich-text-toolbar">
          <div class="rich-text-buttons">
            <.rich_text_button attribute="bold" key="b" icon="bold" title="Bold" />
            <.rich_text_button attribute="italic" key="i" icon="italic" title="Italic" />
            <.rich_text_button
              attribute="href"
              action="link"
              key="k"
              icon="link"
              title="Link"
            />
            <.rich_text_button attribute="bullet" icon="list" title="Bulleted list" />
            <.rich_text_button
              attribute="number"
              icon="list-ordered"
              title="Numbered list"
            />
          </div>
          <div data-trix-dialogs>
            <div class="rich-text-dialog" data-trix-dialog="href" data-trix-dialog-attribute="href">
              <div class="rich-text-dialog-row">
                <input
                  type="url"
                  name="href"
                  class="input-sm"
                  placeholder="https://"
                  aria-label="Link"
                  autocomplete="off"
                  data-1p-ignore
                  data-trix-input
                  data-trix-validate-href
                  required
                  disabled
                />
                <.button type="button" size={:sm} data-trix-method="setAttribute">Add link</.button>
                <.button
                  type="button"
                  size={:sm}
                  class="rich-text-remove-link"
                  data-trix-method="removeAttribute"
                >
                  Remove link
                </.button>
              </div>
            </div>
          </div>
        </trix-toolbar>
        <trix-editor
          id={"#{@id}-editor"}
          input={@id}
          toolbar={"#{@id}-toolbar"}
          class="rich-text-editor prose"
          {@rest}
        >
        </trix-editor>
      </div>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <div class={["mb-6", @errors != [] && "field-error", @field_class]}>
      <.label :if={@label != nil} for={@id}>{@label}{render_slot(@label_end)}</.label>
      <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
      <.error :for={msg <- @errors}>{msg}</.error>
      <input
        type={@type}
        name={@name}
        id={@id}
        value={Phoenix.HTML.Form.normalize_value(@type, @value)}
        class={[@errors != [] && "is-invalid", @class]}
        {@rest}
      />
      {render_slot(@below)}
    </div>
    """
  end

  defp select(assigns) do
    ~H"""
    <div class={["mb-6", @errors != [] && "field-error", @field_class]}>
      <.label :if={@label != nil} for={@id}>{@label}{render_slot(@label_end)}</.label>
      <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
      <.error :for={msg <- @errors}>{msg}</.error>
      <select
        id={@id}
        name={@name}
        class={[@errors != [] && "is-invalid", @class]}
        multiple={@multiple}
        {@rest}
      >
        <option :if={@prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
    </div>
    """
  end

  # More options than a phone lists at once.
  @select_max 12

  @doc """
  Whether `options` are too many for a select: over 12, counting every group's. The one
  place that decides between a select and a combobox: `<.input type="select">` and a
  filter bar's menu ask it, and `Web.SelectTest` fails on a select that doesn't. See
  /styles/forms#select.
  """
  def long_list?(options), do: count_options(options) > @select_max

  defp count_options(options) do
    Enum.sum_by(options, fn
      {_group, grouped} when is_list(grouped) -> count_options(grouped)
      :hr -> 0
      _option -> 1
    end)
  end

  @doc """
  What a combobox takes to stand in for a select of `options` with `prompt`, sending the
  same params. It keeps its pick while people type, as the select did. The select's empty
  choice, its prompt or an option with a blank value such as None, is the combobox's own:
  listed first and shown while nothing is picked. A select's lines between options go.
  """
  def combobox_for(options, prompt) do
    options = Enum.reject(options, &(&1 == :hr))
    blank = Enum.find(options, &blank_option?/1)
    options = List.delete(options, blank)

    case prompt || (blank && elem(blank, 0)) do
      nil ->
        %{options: options, prompt: nil, clearable: false, placeholder: nil}

      "" ->
        %{options: options, prompt: "", clearable: false, placeholder: nil}

      label ->
        %{options: options, prompt: label, clearable: true, placeholder: label}
    end
  end

  defp blank_option?({_label, value}), do: value in ["", nil]
  defp blank_option?(_option), do: false

  defp as_combobox(assigns) do
    box = combobox_for(assigns.options, assigns.prompt)

    rest =
      if box.placeholder,
        do: Map.put_new(assigns.rest, :placeholder, box.placeholder),
        else: assigns.rest

    assigns
    |> assign(type: "combobox", options: box.options, prompt: box.prompt, rest: rest)
    |> assign(clearable: box.clearable, keep_pick: true)
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, required: true
  attr :i, :integer, required: true
  attr :picked, :any, required: true
  attr :disabled?, :boolean, required: true
  attr :rest, :map, required: true

  defp radio_input(assigns) do
    ~H"""
    <input
      type="radio"
      id={if @i == 0, do: @id, else: "#{@id}_#{@value}"}
      name={@name}
      value={@value}
      checked={!@disabled? and to_string(@picked) == to_string(@value)}
      disabled={@disabled?}
      {@rest}
    />
    """
  end

  defp radio_choice({label, value}, i), do: {label, value, nil, false, i}
  defp radio_choice({label, value, hint}, i), do: {label, value, hint, false, i}

  defp radio_choice({label, value, hint, opts}, i),
    do: {label, value, hint, Keyword.get(opts, :disabled, false), i}

  # A changeset form after a failed save: its action is :insert or :update, not :validate.
  defp saved?(%Phoenix.HTML.Form{source: %Ecto.Changeset{action: action}}),
    do: action not in [nil, :validate, :ignore]

  defp saved?(_form), do: false

  attr :attribute, :string, required: true
  attr :action, :string, default: nil
  attr :key, :string, default: nil
  attr :icon, :string, required: true, values: @icon_names
  attr :title, :string, required: true

  # Trix's own buttons: it reads the data attributes and marks the active one.
  defp rich_text_button(assigns) do
    ~H"""
    <button
      type="button"
      class="rich-text-button"
      data-trix-attribute={@attribute}
      data-trix-action={@action}
      data-trix-key={@key}
      title={@title}
      aria-label={@title}
      tabindex="-1"
    >
      <.icon name={@icon} />
    </button>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true, doc: "the text typed"
  attr :minutes, Phoenix.HTML.FormField, required: true, doc: "the minutes it reads as"
  attr :label, :string, required: true

  @doc """
  A box for how long something takes, as Service.Convert.parse_duration/1 reads it: "45m",
  "2h", "2.5h", "1h 30m". Under it, once it reads, what it reads as: "Reads as 2h 30m."
  Chores' Time and a template's Duration. See /styles/duration-input.
  """
  def duration_input(assigns) do
    %{field: field, minutes: minutes} = assigns
    assigns = assign(assigns, read: !duration_error?(field) && minutes.value)

    ~H"""
    <div class="max-w-xs">
      <.input field={@field} label={@label} autocomplete="off">
        Like 45m, 2h, or 2.5h.
        <:below>
          <p :if={@read} id={"#{@field.id}-read"} class="hint mt-1">
            Reads as {Service.Format.duration(@read)}.
          </p>
        </:below>
      </.input>
    </div>
    """
  end

  # A changeset's error shows only after a save, but the box reads as nothing from the
  # moment it's typed wrong.
  defp duration_error?(%{form: %{source: %Ecto.Changeset{errors: errors}}, field: name}),
    do: Keyword.has_key?(errors, name)

  defp duration_error?(field), do: field.errors != []

  @doc """
  Renders a select you type into (#324): a text box that lists the options containing every
  word typed. The hidden `<select>` is what the form submits, so the event and its params
  are the same as for a select. `options` take `options_for_select/2`'s shape, so
  `{group, [{name, value}]}` lists the options under a heading per group. `<.input
  type="combobox">` adds the label; use this one where the field has an aria-label
  instead. `size={:sm}` is for a row of small controls. The x at its end clears it.
  `free_text` is for an answer people may type new, such as a role: the text box itself is
  the field, and the options only suggest. An option given as `[key: label, value: id,
  "data-hint": text]` shows its hint under its label in the list. `keyboard={false}` is for
  a short list people read rather than search: a phone keeps its keyboard closed, so the
  list has the screen. `keep_pick` is for one that stands in for a select: typing only
  searches, and text left without a pick goes back to the last one. With no `prompt` it
  has no empty choice, and the x empties only the text. See /styles/combobox.

  `<.input type="select">` draws this by itself past 12 options, so write a select for one
  answer from a list and this only for what a select can't do.

  ## Examples

      <.input type="combobox" name="group_id" id="group-id" label="Group" prompt="Select a group"
        options={@options} value="" />

      <.combobox id="target" name="target" size={:sm} options={@options}
        aria-label="Group or endorsement" />

      <.input type="combobox" field={@form[:position]} label="Role" free_text
        options={@roles} />
  """
  attr :id, :string, required: true, doc: "the text box's id, for its label"
  attr :name, :string, required: true
  attr :value, :any, default: nil
  attr :options, :list, required: true

  attr :prompt, :string,
    default: nil,
    doc: "the select's empty option, sent when nothing is picked"

  attr :clearable, :boolean,
    default: false,
    doc: "lists the prompt first, so picking it empties the value, as a filter's All"

  attr :free_text, :boolean,
    default: false,
    doc: "the text box is the field and takes any text; the options only suggest"

  attr :keyboard, :boolean,
    default: true,
    doc: "false keeps a phone's keyboard closed when the box is tapped, for a short list"

  attr :keep_pick, :boolean,
    default: false,
    doc: "stands in for a select: typing only searches, and text left without a pick goes back"

  # Not "name": Safari offers contacts to a field whose placeholder says it.
  attr :placeholder, :string, default: "Type to search"
  attr :size, :atom, values: [:md, :sm], default: :md
  attr :class, :any, default: nil, doc: "on the wrapper; is-invalid marks the text box"
  attr :rest, :global, include: ~w(disabled)

  def combobox(assigns) do
    ~H"""
    <div
      id={"#{@id}-combobox"}
      class={["combobox", @size == :sm && "input-sm", @class]}
      phx-hook="Combobox"
      data-clearable={@clearable}
      data-free-text={@free_text}
      data-keep-pick={@keep_pick}
    >
      <%!-- With free text the select only holds the suggestions and the text box is sent.
        Its blank placeholder lets the CSS hide the x while it is empty. --%>
      <select
        id={"#{@id}-select"}
        name={!@free_text && @name}
        class="hidden"
        tabindex="-1"
        aria-hidden="true"
      >
        <option :if={!@keep_pick or @prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
      <div id={"#{@id}-ui"} phx-update="ignore">
        <div class="combobox-input">
          <input
            type="text"
            id={@id}
            name={@free_text && @name}
            value={@free_text && @value}
            role="combobox"
            aria-autocomplete="list"
            aria-expanded="false"
            aria-controls={"#{@id}-listbox"}
            autocomplete="off"
            inputmode={!@keyboard && "none"}
            placeholder={if @free_text, do: " ", else: @placeholder}
            class={@size == :sm && "input-sm"}
            {@rest}
          />
          <button type="button" id={"#{@id}-clear"} class="combobox-clear" aria-label="Clear">
            <.icon name="x" />
          </button>
          <.icon name="chevron-down" class="combobox-chevron" />
        </div>
        <ul id={"#{@id}-listbox"} role="listbox" class="combobox-list" hidden></ul>
      </div>
    </div>
    """
  end

  @doc """
  Renders a switch: a setting that takes effect the moment it's tapped, with the label on
  the leading edge and the switch on the trailing edge. Inside a form with a save button,
  use a checkbox instead. See /styles/switches.

  `compact` puts a small, muted label and the switch together on the trailing edge. It's
  for one page-level setting under the page's main action, not a list of settings.

  ## Examples

      <.switch id="email-switch" label="Email me when a refresh fails">
        Sent to the address on your account.
      </.switch>

      <.switch id="sound-switch" label="Sound" compact />
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :checked, :boolean, default: false
  attr :compact, :boolean, default: false
  attr :beta, :boolean, default: false, doc: "a Beta badge after the label"
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(disabled name value)

  slot :inner_block, doc: "an optional hint under the label, not shown when compact"

  def switch(%{compact: true} = assigns) do
    ~H"""
    <div class={["switch-row justify-end", @class]}>
      <label for={@id} class="hint cursor-pointer">{@label}</label>
      <input type="checkbox" role="switch" id={@id} class="switch" checked={@checked} {@rest} />
    </div>
    """
  end

  def switch(assigns) do
    ~H"""
    <div class={["switch-row", @class]}>
      <div class="grow">
        <div class="flex items-center gap-2">
          <label for={@id} class="cursor-pointer font-semibold">{@label}</label>
          <.badge :if={@beta} id={"#{@id}-beta"} kind={:warning}>Beta</.badge>
        </div>
        <span :if={@inner_block != []} id={"#{@id}-hint"} class="hint block">
          {render_slot(@inner_block)}
        </span>
      </div>
      <input
        type="checkbox"
        role="switch"
        id={@id}
        class="switch"
        checked={@checked}
        aria-describedby={@inner_block != [] && "#{@id}-hint"}
        {@rest}
      />
    </div>
    """
  end

  @doc """
  Renders an icon: one of [Lucide](https://lucide.dev)'s, copied into `assets/icons` by
  `bin/icons`. It takes the text colour.

  `size` is `:sm` (16px) beside small text, `:md` (20px) beside body text, and `:lg`
  (24px) on its own line. Lines are 1.5px at every size. The plugin in
  `assets/vendor/icons.js` builds a class for each file, and `.icon` in
  `components/icon.css` draws it. Every icon is on the style guide's Icons page.

  ## Examples

      <.icon name="x" size={:lg} />
      <.icon name="chevron-right" size={:sm} class="breadcrumb-separator" />
      <.icon name="rotate-ccw-square" />
  """
  attr :name, :string, required: true, values: @icon_names
  attr :size, :atom, default: :md, values: [:sm, :md, :lg]
  attr :class, :any, default: nil

  def icon(%{name: name} = assigns) when name in @icon_names do
    ~H"""
    <span class={["icon", "icon-#{@name}", @size != :md && "icon-#{@size}", @class]} />
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      transition:
        {"transition-all transform ease-out duration-300",
         "opacity-0 translate-y-4 md:translate-y-0 md:scale-95",
         "opacity-100 translate-y-0 md:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all transform ease-in duration-200",
         "opacity-100 translate-y-0 md:scale-100",
         "opacity-0 translate-y-4 md:translate-y-0 md:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # When using gettext, we typically pass the strings we want
    # to translate as a static argument:
    #
    #     # Translate the number of files with plural rules
    #     dngettext("errors", "1 file", "%{count} files", count)
    #
    # However the error messages in our forms and APIs are generated
    # dynamically, so we need to translate them by calling Gettext
    # with our gettext backend as first argument. Translations are
    # available in the errors.po file (as we use the "errors" domain).
    if count = opts[:count] do
      Gettext.dngettext(Web.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(Web.Gettext, "errors", msg, opts)
    end
  end

  @doc """
  What to do about a LiveView upload's error, for its `<.error>`. `kinds` names the files
  the upload takes, such as "a photo or a PDF".
  """
  def upload_error(:too_large, upload, _kinds),
    do: "That file is too large. Use one under #{Service.Format.file_size(upload.max_file_size)}."

  def upload_error(:not_accepted, _upload, kinds), do: "Select #{kinds}."
  def upload_error(:too_many_files, _upload, _kinds), do: "Select one file."
  def upload_error(_error, _upload, _kinds), do: "That file did not upload. Try again."
end

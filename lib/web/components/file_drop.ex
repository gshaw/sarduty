defmodule Web.Components.FileDrop do
  @moduledoc """
  A file drop, in two forms. The box (`file_drop/1`) is a field on a form that takes one
  file, dropped on it, pasted on the page, or picked with its Add button. On a list
  (`list_drop/1`), a list people add files to right where they see it takes many,
  dropped anywhere on it or pasted. On a phone, an iPad, or a narrow window either is
  its button alone. Its CSS is assets/css/components/file_drop.css, the paste is the
  FileDrop hook (assets/js/file_drop.js), and /styles/file-drop shows both.
  """
  use Phoenix.Component

  import Web.Components.A
  import Web.Components.Core, only: [error: 1, hint: 1, icon: 1, label: 1, upload_error: 3]

  @doc """
  Renders a file drop for one upload from `allow_upload/3`, with its label, hint, errors,
  and the file chosen. Selecting Remove sends `cancel-upload` with the entry's `ref`.
  `kinds` names what it takes, for the box and the errors: "a photo or a PDF". `button`
  is the Add button's words, a verb and the thing: "Add certificate". `errors`
  are more messages for the field, such as the changeset's. `current` shows the file it
  has now, such as a logo, above the box.

  ## Examples

      <.file_drop id="certificate-file" upload={@uploads.certificate} label="Certificate"
        kinds="a photo or a PDF" button="Add certificate">
        A photo or a PDF, up to 10 MB.
      </.file_drop>
  """
  attr :id, :string, required: true
  attr :upload, :map, required: true
  attr :label, :string, required: true
  attr :kinds, :string, required: true
  attr :button, :string, default: "Add file"
  attr :errors, :list, default: []
  attr :class, :any, default: nil, doc: "on the box"
  slot :inner_block, doc: "the hint"
  slot :current, doc: "the file it has now"

  def file_drop(assigns) do
    %{upload: upload, kinds: kinds, errors: errors} = assigns

    # The upload's errors and each file's, then the field's own.
    entry_errors = Enum.flat_map(upload.entries, &upload_errors(upload, &1))

    messages =
      (upload_errors(upload) ++ entry_errors)
      |> Enum.map(&upload_error(&1, upload, kinds))
      |> Enum.concat(errors)
      |> Enum.uniq()

    assigns = assign(assigns, messages: messages)

    ~H"""
    <div id={@id} class={["mb-6", @messages != [] && "field-error"]}>
      <.label for={@upload.ref}>{@label}</.label>
      <.hint :if={@inner_block != []}>{render_slot(@inner_block)}</.hint>
      <.error :for={message <- @messages}>{message}</.error>
      <div :if={@current != []} class="mb-2">{render_slot(@current)}</div>
      <div
        id={"#{@id}-drop"}
        class={["file-drop", @messages != [] && "is-invalid", @class]}
        phx-drop-target={@upload.ref}
        phx-hook="FileDrop"
        data-upload={@upload.name}
      >
        <div :for={entry <- @upload.entries} id={"#{@id}-#{entry.ref}"} class="file-drop-file media">
          <.live_img_preview
            :if={String.starts_with?(entry.client_type, "image/")}
            entry={entry}
            class="file-drop-thumb"
          />
          <span :if={!String.starts_with?(entry.client_type, "image/")} class="file-drop-doc">
            <.icon name="file" size={:lg} class="size-12" />
          </span>
          <div>
            <span class="block">{entry.client_name}</span>
            <span class="hint block">{Service.Format.file_size(entry.client_size)}</span>
            <.a
              href="#"
              phx-click="cancel-upload"
              phx-value-ref={entry.ref}
              aria-label={"Remove #{entry.client_name}"}
            >Remove</.a>
          </div>
        </div>
        <%!-- The icon's classes are utilities, which win over component CSS, so the span
          is what hides and colours it. --%>
        <span class="file-drop-icon" aria-hidden="true">
          <.icon name="upload" size={:lg} class="size-8" />
        </span>
        <span class="file-drop-text">Drop {@kinds} here, or paste one.</span>
        <%!-- sr-only, not hidden: the keyboard and screen readers still reach it. --%>
        <.live_file_input upload={@upload} class="sr-only" />
        <label for={@upload.ref} class="btn">{@button}</label>
      </div>
    </div>
    """
  end

  @doc """
  Renders a list that takes files dropped anywhere on it, or pasted on the page, for an
  upload from `allow_upload/3` that takes many. While files are over it, it shows a
  dashed edge and Drop to add files. Its Add files button opens the file picker, in the
  list's `<:add>`. With no `upload`, for someone who can't add, it's the list alone.
  On a phone, an iPad, or a narrow window it takes no drop (the FileDrop hook). Inside,
  words about dropping go in `.drop-words`, which hides there, and their stand-in in
  `.no-drop-words`.

  ## Examples

      <.list_drop id="files" upload={@uploads.files}>the Add row and the list</.list_drop>
  """
  attr :id, :string, required: true
  attr :upload, :map, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def list_drop(assigns) do
    ~H"""
    <section
      id={@id}
      class={["list-drop", @class]}
      phx-drop-target={@upload && @upload.ref}
      phx-hook={@upload && "FileDrop"}
      data-upload={@upload && @upload.name}
      data-many={@upload && "true"}
    >
      <div :if={@upload} class="list-drop-hint" aria-hidden="true">
        <span class="list-drop-pill"><.icon name="upload" size={:sm} />Drop to add files</span>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end
end

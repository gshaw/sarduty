defmodule Web.Components.OffCall do
  use Web, :function_component

  alias Web.OnCallText

  attr :time, :map, required: true, doc: "a time, an away period, or hours only D4H has"
  attr :waiting, :map, required: true, doc: "an App.Operation.MatchOffCall.Waiting"
  attr :service, :string, required: true

  @doc "Under a time's hours in a table: that D4H does not have it yet, or still does (#1267)."
  def waiting_hint(assigns) do
    assigns =
      assign(assigns,
        text: OnCallText.waiting_text(assigns.time, assigns.waiting, assigns.service)
      )

    ~H"""
    <span :if={@text} class="off-call-waiting hint block font-normal">{@text}</span>
    """
  end
end

defmodule Web.MarkFixed do
  @moduledoc """
  Mark fixed (#407), on an item's Checks tab and on Checks › Problems, for team admins.
  Its confirm waits on the service's read of the item, so the page asks it: `ask/2` on
  the row's button, then `dialog/1`, and `answer/2` when the team admin answers. The page
  lists `ask-fix`, `mark-fixed`, and `cancel-fix` as events for team admins only, and
  reloads its problems after `answer/2`. See App.Operation.MarkProblemFixed.
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [put_flash: 3]
  import Web.Components.Messages, only: [confirm_dialog: 1]

  alias App.Operation.MarkProblemFixed
  alias Phoenix.LiveView.JS

  @doc "Opens the confirm for the team's problem `id`, or says it's closed."
  def ask(socket, id, warning \\ nil) do
    case MarkProblemFixed.ask(socket.assigns.current_team, id) do
      %{problem: %{closed_at: nil} = problem, others: others, status: status} ->
        confirm = MarkProblemFixed.confirm(problem, others, status)
        confirm = if warning, do: %{confirm | warning: warning}, else: confirm
        id = "mark-fixed-dialog-#{problem.id}-#{System.unique_integer([:positive])}"
        assign(socket, fixing: Map.merge(confirm, %{problem: problem, id: id}))

      _closed_or_none ->
        socket |> assign(fixing: nil) |> put_flash(:error, "This problem is already closed.")
    end
  end

  @doc "Closes the confirm."
  def cancel(socket), do: assign(socket, fixing: nil)

  @doc "Marks the problem the confirm asked about fixed, with the choice made in it."
  def answer(%{assigns: %{fixing: %{problem: problem} = fixing}} = socket, params) do
    %{current_team: team, current_user: user} = socket.assigns
    choice = if params["#{fixing.id}-choice"] == "return", do: :return, else: :fixed

    result =
      MarkProblemFixed.call(team, problem.id, choice, fixing.shown, user, DateTime.utc_now())

    answered(socket, result, problem)
  end

  def answer(socket, _params), do: socket

  defp answered(socket, {:ok, :fixed}, _problem),
    do: socket |> cancel() |> put_flash(:info, "Marked fixed.")

  defp answered(socket, {:ok, :returned}, %{equipment_item: item}),
    do: socket |> cancel() |> put_flash(:info, "Marked fixed. #{item.title} is in service.")

  defp answered(socket, {:error, :found_since}, %{equipment_item: item} = problem),
    do: ask(socket, problem.id, "A problem was found on #{item.title} after you opened this.")

  defp answered(socket, {:error, reason}, _problem) when reason in [:closed, :not_found],
    do: socket |> cancel() |> put_flash(:error, "This problem is already closed.")

  defp answered(socket, {:error, text}, _problem),
    do: socket |> cancel() |> put_flash(:error, text)

  attr :fixing, :map, default: nil, doc: "ask/2's"

  @doc "The confirm, while one is asked. Each ask renders a new one, so it opens again."
  def dialog(assigns) do
    ~H"""
    <.confirm_dialog
      :if={@fixing}
      id={@fixing.id}
      phx-hook="AskDialog"
      phx-mounted={JS.ignore_attributes(["open"])}
      data-confirm-event="mark-fixed"
      data-cancel-event="cancel-fix"
      question={@fixing.question}
      body={@fixing.body}
      warning={@fixing.warning}
      choices={@fixing.choices}
      choice="fixed"
      action="Mark fixed"
    />
    """
  end
end

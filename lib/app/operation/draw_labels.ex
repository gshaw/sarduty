defmodule App.Operation.DrawLabels do
  @moduledoc """
  Item labels as a PDF (#1224): a US Letter sheet of 1 × 2⅝ in labels, 3 across and 10
  down where Avery 5160 and the weatherproof 5520 put them. Each label has its code's QR
  code on the left, the code large beside it, and the team's name under that. The QR
  code holds the code and nothing else, so a scanner types what the label says. One
  Typst drawing, `priv/typst/item_labels.typ`, drawn the way checklist stickers are
  (`DrawStickers.draw/4`).
  """

  alias App.Model.Team
  alias App.Operation.DrawStickers

  @doc "`{:ok, pdf}` or `{:error, reason}`, for `codes`, in order."
  def call(%Team{} = team, codes) do
    %{data: data, qr_texts: qr_texts} = drawing(team, codes)
    DrawStickers.draw("item_labels.typ", "labels", data, qr_texts)
  end

  @doc """
  Pure. What the drawing reads: the team's name and each label's code, and the text of
  each label's QR code, in the same order.
  """
  def drawing(%Team{} = team, codes) do
    %{data: %{team: team.name, labels: Enum.map(codes, &%{code: &1})}, qr_texts: codes}
  end
end

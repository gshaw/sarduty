defmodule App.Operation.DrawStickers do
  @moduledoc """
  Checklist stickers as a PDF (#407 R44): Letter sheets of 2 × 4 in labels, 10 a sheet,
  two across and five down where Avery 5163 puts them, so the same PDF prints on a sheet
  of labels or plain paper. Each has the item's QR code, its name, "Scan to check it",
  and the team. One Typst drawing, `priv/typst/check_stickers.typ`.

  Print sticker draws one item on the first label; Print stickers every item a
  checklist covers, once each, A to Z.
  """

  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.Team
  alias Service.Typst

  @per_sheet 10

  @doc "Every item the team's checklists cover now, once each, A to Z."
  def covered(%Team{} = team) do
    team
    |> Checklist.get_all()
    |> Checklist.covered_items_by_id()
    |> Map.values()
    |> List.flatten()
  end

  @doc "`{:ok, pdf}` or `{:error, reason}`, for `items`, as `sheets/2` lays them out."
  def call(%Team{} = team, items) do
    sheets = sheets(team, items)
    labels = List.flatten(sheets)

    files =
      labels
      |> Enum.with_index()
      |> Map.new(fn {label, i} ->
        {"qr-#{i}.svg", label.url |> EQRCode.encode() |> EQRCode.svg()}
      end)
      |> Map.put("stickers.typ", File.read!(template()))
      |> Map.put(
        "stickers.json",
        Jason.encode!(%{team: "#{team.name} · SAR Duty", sheets: sheets})
      )

    Typst.compile(~s|#import "stickers.typ": *\n#sheets(json("stickers.json"))\n|, files)
  end

  @doc """
  Pure. The labels, `%{name:, url:}`, in sheets of 10: each item once, A to Z, ignoring
  case. The url is the sticker's link (`Web.CheckSticker.url/2`).
  """
  def sheets(%Team{} = team, items) do
    items
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&{String.downcase(&1.title), &1.id})
    |> Enum.map(&label(team, &1))
    |> Enum.chunk_every(@per_sheet)
  end

  defp label(team, %EquipmentItem{} = item),
    do: %{name: item.title, url: Web.CheckSticker.url(team, item)}

  defp template, do: Application.app_dir(:sarduty, "priv/typst/check_stickers.typ")
end

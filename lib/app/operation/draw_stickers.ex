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
  alias Service.NameSort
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

    draw(
      "check_stickers.typ",
      "sheets",
      %{team: "#{team.name} · SAR Duty", sheets: sheets},
      sheets |> List.flatten() |> Enum.map(& &1.url)
    )
  end

  @doc """
  `{:ok, pdf}` or `{:error, reason}`: `drawing`, a function of `template` in
  `priv/typst`, run on `data`, with each of `qr_texts` as a QR code, `qr-N.svg`, N
  counting from 0. Item labels draw with it too (App.Operation.DrawLabels).
  """
  def draw(template, drawing, data, qr_texts) do
    template_path = Application.app_dir(:sarduty, "priv/typst/#{template}")

    files =
      qr_texts
      |> qr_files()
      |> Map.merge(%{
        "drawing.typ" => File.read!(template_path),
        "data.json" => Jason.encode!(data)
      })

    Typst.compile(~s|#import "drawing.typ": *\n##{drawing}(json("data.json"))\n|, files)
  end

  @doc "Pure. Each text's QR code as an SVG, by its file name, `qr-N.svg`."
  def qr_files(qr_texts) do
    qr_texts
    |> Enum.with_index()
    |> Map.new(fn {text, i} -> {"qr-#{i}.svg", text |> EQRCode.encode() |> EQRCode.svg()} end)
  end

  @doc """
  Pure. The labels, `%{name:, url:}`, in sheets of 10: each item once, A to Z. The url is the sticker's link (`Web.CheckSticker.url/2`).
  """
  def sheets(%Team{} = team, items) do
    items
    |> Enum.uniq_by(& &1.id)
    |> NameSort.by_title()
    |> Enum.map(&label(team, &1))
    |> Enum.chunk_every(@per_sheet)
  end

  defp label(team, %EquipmentItem{} = item),
    do: %{name: item.title, url: Web.CheckSticker.url(team, item)}
end

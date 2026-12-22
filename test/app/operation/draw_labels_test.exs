defmodule App.Operation.DrawLabelsTest do
  use ExUnit.Case, async: true

  alias App.Model.Team
  alias App.Operation.DrawLabels
  alias App.Operation.DrawStickers
  alias App.Operation.ReserveLabels

  @team %Team{subdomain: "coastrange", name: "Coast Range SAR"}

  test "each label's QR code holds exactly the code it prints (#1224 DW1)" do
    codes = ReserveLabels.codes("CR-", "0101", 30, MapSet.new())

    %{data: data, qr_texts: qr_texts} = DrawLabels.drawing(@team, codes)
    qr_files = DrawStickers.qr_files(qr_texts)

    assert data.team == "Coast Range SAR"
    assert length(data.labels) == 30

    for {label, n} <- Enum.with_index(data.labels) do
      assert Enum.at(qr_texts, n) == label.code
      assert qr_files["qr-#{n}.svg"] == label.code |> EQRCode.encode() |> EQRCode.svg()
    end
  end

  test "a sheet of 30 draws as a PDF" do
    codes = ReserveLabels.codes("CR-", "0101", 30, MapSet.new())

    assert {:ok, "%PDF" <> _rest} = DrawLabels.call(@team, codes)
  end
end

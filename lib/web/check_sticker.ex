defmodule Web.CheckSticker do
  @moduledoc """
  A checklist sticker's link (#407 R45): the run page's full address, which its QR code
  holds. Printed stickers hold it, so it never moves (docs/urls.md). Check several reads
  it back from here too, so the two can't drift.

  A sticker is read by its path alone, on any host, so a sticker keeps working if the
  host changes (AS21). The id it holds is looked up through the current team, never by
  itself.
  """

  use Web, :verified_routes

  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.Team

  def url(%Team{} = team, %EquipmentItem{} = item),
    do: Web.Endpoint.url() <> ~p"/teams/#{team}/equipment/#{item}/checks/new"

  @doc "The item id a scanned `code` holds when it's one of `team`'s stickers, or nil."
  def item_id(code, %Team{} = team) when is_binary(code) do
    prefix = ~p"/teams/#{team}/equipment" <> "/"

    with %URI{path: "/" <> _ = path} <- code |> String.trim() |> URI.parse(),
         ^prefix <> rest <- path,
         [id, "checks", "new"] <- String.split(rest, "/", trim: true),
         {id, ""} <- Integer.parse(id) do
      id
    else
      _other -> nil
    end
  end

  @doc """
  What a scan does on Check several (R49), from `item`, the team's item its sticker
  names or nil, whether `checklist` covers it, and the ids already in the list:
  `{:add, text}`, `:nothing` for one already listed, or `{:error, text}`.
  """
  def scan(%Team{} = team, %Checklist{} = checklist, item, covered?, listed_ids) do
    cond do
      item == nil -> {:error, "That isn't a #{team.name} sticker."}
      item.id in listed_ids -> :nothing
      !covered? -> {:error, "#{item.title} isn't on #{checklist.name}."}
      true -> {:add, "Added #{item.title}."}
    end
  end
end

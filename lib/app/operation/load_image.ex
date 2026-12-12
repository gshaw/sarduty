defmodule App.Operation.LoadImage do
  @moduledoc """
  A member's photo or a team's logo as a PNG, shaped for a pass, a page, or a letter. Falls back to
  the placeholder photo or SAR Duty's logo when D4H has none or the image won't decode,
  so a bad image never fails a pass.
  """

  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.Member
  alias App.Model.Organization
  alias App.Model.Team

  require Logger

  # The passes' navy, behind the photo in Google's banner.
  @navy "#1c2d42"

  # Google's recommended hero image size.
  @banner_width 1032
  @banner_height 336

  @doc """
  `:square` for /verify, the member page, and the Apple thumbnail; `:banner` for the
  Google hero image. Fetches with the team's D4H key unless given another context.
  Expects the member with `:team` preloaded.
  """
  def photo(%Member{} = member, shape, d4h \\ nil) do
    d4h = d4h || D4H.build_context_from_team(member.team)

    bytes =
      case D4H.fetch_member_image(d4h, member.d4h_member_id) do
        {:ok, image, _filename} -> image
        {:error, _response} -> nil
      end

    shape_or_default(bytes, &shape_photo(&1, shape), default_photo())
  end

  @doc "The placeholder photo, shaped as `photo/3` shapes one. For the sample ID cards (#854)."
  def placeholder_photo(shape), do: shape!(default_photo(), &shape_photo(&1, shape))

  @doc """
  The member's photo for a page header, square, or nil when D4H has none or it won't
  decode, so the page shows their initials instead of the placeholder.
  """
  def page_photo(%Member{} = member) do
    d4h = D4H.build_context_from_team(member.team)

    with {:ok, bytes, _filename} <- D4H.fetch_member_image(d4h, member.d4h_member_id),
         {:ok, png} <- shape_photo(bytes, :square) do
      png
    else
      _none -> nil
    end
  end

  @doc """
  The member's photo as the team's records keep it, uncropped, for Download original
  photo and Clean up this photo. `{:ok, bytes, content_type}`, or `:error` when there is
  none. Expects the member with `:team` preloaded.
  """
  def original_photo(%Member{} = member) do
    d4h = D4H.build_context_from_team(member.team)

    case D4H.fetch_member_original(d4h, member.d4h_member_id) do
      {:ok, bytes, content_type} -> {:ok, bytes, content_type}
      {:error, _reason} -> :error
    end
  end

  @doc """
  `:round` for Google's circle, padded so the circle clips nothing; `:square` for the
  tax credit letter, the dashboards, and the verify page; `:icon` for the Apple icon; `:logo` for the Apple
  logo, which Wallet fits in a wide strip.
  """
  def logo(%Team{} = team, shape) do
    bytes = if path = Team.logo_file(team.subdomain), do: File.read!(path)
    shape_or_default(bytes, &shape_logo(&1, shape), default_logo())
  end

  @doc """
  The organization's logo from the file store, shaped like a team's, or nil when it has
  none or the store can't give it.
  """
  def organization_logo(%Organization{logo_at: nil}, _shape), do: nil

  def organization_logo(%Organization{} = organization, shape) do
    case organization_logo_bytes(organization) do
      {:ok, bytes} ->
        shape!(bytes, &shape_logo(&1, shape))

      {:error, reason} ->
        Logger.warning("organization logo not read: #{inspect(reason)}")
        nil
    end
  end

  # Read from the file store once per logo, then from memory: the team dashboard and
  # every form on an activity read it (#1067). Keyed by logo_at, so a new logo is read
  # anew. A few organizations, each logo at most 480 pixels wide.
  defp organization_logo_bytes(%Organization{id: id, logo_at: logo_at} = organization) do
    cache_key = {__MODULE__, :organization_logo, id}

    case :persistent_term.get(cache_key, nil) do
      {^logo_at, bytes} -> {:ok, bytes}
      _missing_or_old -> fetch_organization_logo(organization, cache_key)
    end
  end

  defp fetch_organization_logo(organization, cache_key) do
    with {:ok, bytes} <- organization |> Organization.logo_key() |> FileStore.get() do
      :persistent_term.put(cache_key, {organization.logo_at, bytes})
      {:ok, bytes}
    end
  end

  defp shape_or_default(nil, fun, default), do: shape!(default, fun)

  defp shape_or_default(bytes, fun, default) do
    case fun.(bytes) do
      {:ok, png} ->
        png

      {:error, reason} ->
        Logger.warning("pass image failed, using the default: #{inspect(reason)}")
        shape!(default, fun)
    end
  end

  defp shape!(bytes, fun) do
    {:ok, png} = fun.(bytes)
    png
  end

  defp shape_photo(bytes, :square), do: Service.Image.square(bytes)

  defp shape_photo(bytes, :banner),
    do: Service.Image.banner(bytes, @banner_width, @banner_height, @navy)

  defp shape_logo(bytes, :round), do: Service.Image.pad_square(bytes, 660, margin: 0.12)
  defp shape_logo(bytes, :square), do: Service.Image.pad_square(bytes, 660)
  defp shape_logo(bytes, :icon), do: Service.Image.pad_square(bytes, 180)
  defp shape_logo(bytes, :logo), do: Service.Image.png(bytes, 480)

  defp default_photo, do: read_priv("static/images/member.png")
  defp default_logo, do: read_priv("apple/sarduty_logo.png")

  defp read_priv(path),
    do: :sarduty |> Application.app_dir(Path.join("priv", path)) |> File.read!()
end

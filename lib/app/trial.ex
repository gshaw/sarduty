defmodule App.Trial do
  @moduledoc """
  The trial on AWS (#109): SAR Duty as it will run there, kept away from real people. This
  branch is never merged, and won't boot without TRIAL=on.

  Nothing leaves it. Every HTTP request the app makes goes through `run/1`, which
  answers all but the trial's own files and Mapbox with an error, so no page or job can
  reach D4H, Records, Twilio, Cloudflare, Apple, or Google, whatever it is given. Email
  and texts stay in the Outbox at /dev/outbox. No job runs on a schedule, and the D4H
  sync and refresh have no queue.
  """

  @doc "Turns every way out off. Before anything else starts."
  def start, do: Req.default_options(adapter: __MODULE__)

  @doc "A Req adapter that only lets the trial's own files and Mapbox through."
  def run(%Req.Request{url: %URI{scheme: "https", host: host}} = request) do
    if host in hosts(), do: Req.Finch.run(request), else: blocked(request)
  end

  def run(request), do: blocked(request)

  # A reason Req never retries, so a page that asks says no at once.
  defp blocked(request), do: {request, %Req.TransportError{reason: :blocked_in_trial}}

  defp hosts do
    files = Application.get_env(:sarduty, App.Adapter.FileStore, [])
    ["api.mapbox.com", "#{files[:bucket]}.s3.#{files[:region]}.amazonaws.com"]
  end

  @doc "Oban's config with nothing on a schedule and no D4H sync or refresh."
  def oban(config) do
    queues = config[:queues] && Keyword.drop(config[:queues], [:sync, :refresh])
    config |> Keyword.delete(:cron) |> Keyword.put(:queues, queues)
  end
end

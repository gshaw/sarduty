defmodule App.Adapter.Twilio do
  @moduledoc """
  Twilio, for texting login codes. Optional: with any of the four TWILIO_* settings
  missing, SAR Duty offers no text login. Dev keeps a text in the Outbox (/dev/outbox,
  docs/outbox.md) instead of sending it unless DEV_SEND_SMS is set, because a dev
  database can hold real members' numbers.
  """

  alias App.Model.DemoTeam
  alias App.Model.OutboxMessage
  alias App.Staging

  require Logger

  @host "https://api.twilio.com"
  @settings [:account_sid, :api_key_sid, :api_key_secret, :from_number]

  @doc "Whether all four settings are present, so texts can go out."
  def configured? do
    config = config()
    Enum.all?(@settings, &(is_binary(config[&1]) and config[&1] != ""))
  end

  @doc "The number texts come from, in E.164."
  def from_number, do: config()[:from_number]

  @doc "Whether a text really goes to Twilio. False in dev unless DEV_SEND_SMS is set."
  def delivers?, do: config()[:deliver] == true

  @doc """
  Texts `body` to an E.164 number. `:ok`, or `{:error, status}`. Every text says whose
  it is, as email does (App.Mailer): a team's id, or `:no_team`. A text for a Try a
  demo team (#857) goes to the team's Outbox instead, like its email.
  """
  def send_sms(to, body, team_id) do
    case send_sms_with_reason(to, body, team_id) do
      {:error, %{status: status}} -> {:error, status}
      result -> result
    end
  end

  @doc """
  Like send_sms/3, with Twilio's own reason when it refuses: `{:error, %{status:,
  code:, message:}}`. The message can repeat the number, so it is for the person who
  typed it (Adminland's test text, #789), never a log.
  """
  def send_sms_with_reason(to, body, team_id) when is_integer(team_id) do
    if DemoTeam.demo?(team_id) do
      OutboxMessage.add_text!(to, body, team_id)
      :ok
    else
      deliver(to, body, team_id)
    end
  end

  def send_sms_with_reason(to, body, :no_team), do: deliver(to, body, nil)

  defp deliver(to, body, team_id) do
    if delivers?() and Staging.sends_to?([to]) do
      post_message(config(), to, body)
    else
      OutboxMessage.add_text!(to, body, team_id)
      :ok
    end
  end

  defp post_message(config, to, body) do
    response =
      [
        base_url: @host,
        url: "/2010-04-01/Accounts/#{config[:account_sid]}/Messages.json",
        method: :post,
        auth: {:basic, "#{config[:api_key_sid]}:#{config[:api_key_secret]}"},
        form: [To: to, From: config[:from_number], Body: body],
        retry: false
      ]
      |> Keyword.merge(Keyword.take(config, [:plug]))
      |> Req.request()

    case response do
      {:ok, %{status: 201}} ->
        :ok

      {:ok, %{status: status, body: body}} ->
        # Twilio's error code, not the body: the body repeats the member's number.
        code = if is_map(body), do: body["code"]
        Logger.warning("Twilio text failed: #{status} code #{inspect(code)}")
        {:error, %{status: status, code: code, message: is_map(body) && body["message"]}}

      {:error, exception} ->
        Logger.warning("Twilio text failed: #{Exception.message(exception)}")
        {:error, %{status: :unreachable, code: nil, message: nil}}
    end
  end

  defp config, do: Application.get_env(:sarduty, __MODULE__, [])
end

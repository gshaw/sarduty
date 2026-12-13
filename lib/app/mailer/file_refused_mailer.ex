defmodule App.Mailer.FileRefusedMailer do
  @moduledoc """
  The email someone gets when SAR Duty deleted a file they added because the virus
  check refused it (#1184 R35, R36): a virus, or a file the check couldn't read.
  """
  import Swoosh.Email

  alias App.Accounts.User
  alias App.Mailer

  @doc """
  Emails `user` about their file: `%{name:, on:, reason:}`, where `on` names its record
  as the file's page does and `reason` is `:virus` or `:unreadable`.
  """
  def deliver(%User{email: email}, team, %{reason: reason} = file) do
    new()
    |> to(email)
    |> from({"SAR Duty", "noreply@sarduty.com"})
    |> subject(subject(reason))
    |> text_body(body(file) <> "\n")
    |> Mailer.for_team(team)
    |> Mailer.deliver()
  end

  @doc "Pure. The subject for `reason`."
  def subject(:virus), do: "SAR Duty deleted a file you added"
  def subject(:unreadable), do: "SAR Duty did not keep a file you added"

  @doc "Pure. What happened to the file, and why."
  def body(%{name: name, on: on, reason: :virus}),
    do:
      "#{name}, which you added to #{on}, failed the virus check. SAR Duty deleted it. " <>
        "Nobody else saw it."

  def body(%{name: name, on: on, reason: :unreadable}),
    do:
      "#{name}, which you added to #{on}, could not be checked for viruses, so SAR Duty " <>
        "did not keep it. A file with a password cannot be checked."
end

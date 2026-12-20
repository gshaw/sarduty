defmodule App.Model.RedactFieldsTest do
  @moduledoc """
  A field that can hold personal data or a secret is `redact: true`, so `inspect` hides
  it. Error messages print a function's arguments with `inspect`, and Honeybadger sends
  the message as it is, so a field without it reaches Honeybadger with any crash that
  touches its record. This fails when a schema field's name says it might hold one,
  unless it is listed below with what it holds. Ids and timestamps never hold one.
  """
  use ExUnit.Case, async: true

  alias App.Model.SafetyReport

  @personal ~r/email|phone|address|contact|note|message|reason|text|description|content|value|token|code|key|secret|sent_to|signature|details/

  # Fields whose names match but hold no one's personal data or secret.
  @not_personal %{
    {App.Model.CheckAnswer, :text} => "a checklist's line or heading, as a team admin wrote it",
    {App.Model.EquipmentProblem, :line_text} => "the checklist line a problem was found on",
    {App.Model.EquipmentProblem, :line_key} => "that line, lowercased, to match it",
    {App.Model.Checklist, :contents} => "whether a checklist lists what D4H says is inside",
    {App.Accounts.UserPasskey, :public_key} => "a passkey's public key, public by design",
    {App.Model.AttentionSnooze, :key} => "which Needs attention item, like retiring",
    {App.Model.AIAsk, :input_tokens} => "how many tokens an AI ask sent, a count",
    {App.Model.AIAsk, :cache_write_tokens} => "how many tokens an AI ask cached, a count",
    {App.Model.AIAsk, :cache_read_tokens} => "how many tokens an AI ask read from cache",
    {App.Model.AIAsk, :output_tokens} => "how many tokens an AI ask got back, a count",
    {App.Model.Certificate, :content_type} => "a file's MIME type",
    {App.Model.SafetyReportFile, :content_type} => "a file's MIME type",
    {App.Model.RecordFile, :content_type} => "a file's MIME type",
    {App.Model.SafetyReport, :files_token} =>
      "the file store's random folder for a report's files, reached only through the app",
    {App.Model.OutboxAttachment, :content_type} => "a file's MIME type",
    {App.Model.ChoreCategory, :description} => "what a team's chore category is for",
    {App.Model.DemoTeam, :code_misses} => "how many wrong codes were tried",
    {App.Model.CustomField, :value_units} => "a D4H field's unit, like km",
    {App.Model.EquipmentItem, :barcode} => "the label on a piece of equipment",
    {App.Model.EquipmentProblem, :found_barcode} =>
      "the label on a piece of equipment a check found, not in D4H",
    {App.Model.EquipmentProblem, :photo_token} =>
      "the file store's random folder for a problem's photo, reached only through the app",
    {App.Model.EquipmentBatchFlag, :code} => "an equipment item's barcode",
    {App.Model.EquipmentBatchItem, :barcode} => "an equipment item's barcode",
    {App.Model.EquipmentBatchItem, :code_key} =>
      "an equipment item's barcode, as a scan matches it",
    {App.Model.EquipmentBatchPhoto, :file_token} =>
      "the file store's random folder for a draft's photo, reached only through the app",
    {App.Model.EquipmentBatchSetup, :title_key} => "a place's, group's, or category's name",
    {App.Model.EquipmentLabel, :code} => "a printed label's code, for an item's barcode",
    {App.Model.EquipmentLabel, :code_key} => "a printed label's code, as a scan matches it",
    {App.Model.Event, :ip_key} => "an event's IP, or its IPv6 /64, shown like `ip`",
    {App.Model.Form, :text} => "an organization's form: what it reads, never values",
    {App.Model.EquipmentItem, :custom_values} => "equipment's own fields",
    {App.Model.GroupMembershipChange, :reason} => "the group rule that made the change",
    {App.Model.Member, :email_problem} => "why email to a member doesn't arrive, as a code",
    {App.Model.MemberCard, :email_status} => "whether an ID card's email was sent",
    {App.Model.LocationBookmark, :address} => "a team's saved place, like a hall",
    {App.Model.Team, :d4h_access_key_owner} => "the key owner's member name, like any name",
    {App.Model.Team, :mailing_address} => "the team's own address on its letters",
    {App.Model.Team, :postal_code} => "the team's own postal code on its forms",
    {App.Model.PhotoAsk, :email_status} => "whether an ask for a photo's email was sent",
    {App.Model.PublishedPDF, :email_status} => "whether a letter's email was sent",
    {App.Model.Template, :custom_values} => "an activity template's defaults",
    {App.Model.Template, :description} => "a template activity's description, like a training's",
    {App.Accounts.UserToken, :context} => "the kind of token: session or login"
  }

  test "a field that might hold personal data or a secret is redacted" do
    {:ok, modules} = :application.get_key(:sarduty, :modules)

    exposed =
      for module <- modules,
          Code.ensure_loaded?(module),
          function_exported?(module, :__schema__, 1),
          module.__schema__(:source),
          field <- module.__schema__(:fields) ++ module.__schema__(:virtual_fields),
          name = Atom.to_string(field),
          Regex.match?(@personal, name),
          not String.ends_with?(name, ["_id", "_at"]),
          field not in module.__schema__(:redact_fields),
          not Map.has_key?(@not_personal, {module, field}),
          do: {module, field}

    assert exposed == [],
           "Give these `redact: true`, or list them in @not_personal with what they hold: " <>
             inspect(exposed)
  end

  # Reports hold injuries and illness (#841), and some of these names say nothing of it.
  test "a safety report's words, place, answers, and file names are redacted" do
    redacted = SafetyReport.__schema__(:redact_fields)

    for field <- ~w(description cause measures address coordinate custom_values documents)a do
      assert field in redacted, "SafetyReport.#{field} isn't redacted"
    end
  end
end

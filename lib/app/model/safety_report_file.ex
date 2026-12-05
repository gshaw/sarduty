defmodule App.Model.SafetyReportFile do
  use App, :model

  alias App.Adapter.FileStore
  alias App.Model.SafetyReport
  alias App.Model.SafetyReportFile

  # A photo or PDF on a waiting safety report (#841), up to 5. The bytes are in the file
  # store under the report's token, as `file`; a photo is already re-encoded with its
  # metadata gone (Service.MemberFile). Kept only while the report waits: deleted
  # once it is accepted into D4H, declined, or deleted. `d4h_document_id` is set once
  # D4H has it, so Send again uploads only the ones left.
  schema "safety_report_files" do
    belongs_to :safety_report, SafetyReport
    field :file, :string
    field :file_name, :string
    field :content_type, :string
    field :file_size, :integer
    field :d4h_document_id, :integer
    timestamps(type: :utc_datetime_usec)
  end

  @max 5

  @doc "The most a report takes."
  def max, do: @max

  @doc "Where its bytes are in the file store."
  def key(%SafetyReport{team_id: team_id, files_token: token}, %SafetyReportFile{file: file}),
    do: FileStore.key(:teams, team_id, :safety_report, token, file)

  @doc "A new file's name in the store: a random token and the extension for its type."
  def new_file(content_type),
    do: "#{FileStore.new_token()}.#{if content_type == "application/pdf", do: "pdf", else: "jpg"}"

  @doc "Whether it is a photo, which shows as an image, rather than a PDF."
  def photo?(%SafetyReportFile{content_type: type}), do: type != "application/pdf"
end

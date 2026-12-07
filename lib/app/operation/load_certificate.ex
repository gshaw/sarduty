defmodule App.Operation.LoadCertificate do
  @moduledoc """
  An award's certificate (#314), fetched from D4H with the team's key each time someone
  opens it: nothing is stored here. The award comes from
  `MemberQualificationAward.find_certificate!/2`, so it is the member's and has one.
  """

  alias App.Model.MemberQualificationAward
  alias App.Model.Team
  alias App.Operation.LoadDocument

  @doc """
  `{:ok, %{body:, content_type:, filename:, inline?:}}`, or `:error` when D4H refuses.
  """
  def call(%Team{} = team, %MemberQualificationAward{} = award),
    do: LoadDocument.call(team, award.d4h_document_id, award.qualification.title, "Certificate")
end

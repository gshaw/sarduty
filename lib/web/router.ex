defmodule Web.Router do
  use Web, :router
  use Honeybadger.Plug

  import Web.UserAuth

  # Honeybadger's default skips only 404s. Other 4xx are the client's doing: a JSON
  # Accept header on a page (406), a stale CSRF token (403), a malformed body (400).
  @impl Plug.ErrorHandler
  def handle_errors(conn, %{reason: reason} = error) do
    if Plug.Exception.status(reason) < 500, do: :ok, else: super(conn, error)
  end

  pipeline :browser do
    plug Web.NullCharacter
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {Web.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers_and_csp
    plug :assign_current_user
    plug Web.Theme
  end

  # The verify site (verify.sarduty.com): a card's QR code opens /<code> here. No login,
  # and the app's session cookie never reaches it, since that cookie is host-only. First,
  # so `/` on this host is the check rather than the home page.
  pipeline :verify do
    plug Web.NullCharacter
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {Web.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers_and_csp
  end

  # The check as JSON, for apps that scan cards (/agents/id-cards). No session or CSRF
  # token: it only reads. "api" has an I, which card codes never do. Apps hold v1, so a
  # change that breaks them goes in /api/v2 beside it.
  pipeline :verify_api do
    plug Web.NullCharacter
    plug :accepts, ["json"]
  end

  # JSON in and out, with no session: Try a demo's API (#857).
  pipeline :api do
    plug :accepts, ["json"]
  end

  # Out of search, still open to agents (#824): the verify site, links that carry a
  # token, and APIs. A header, not a meta tag, so it covers images and JSON too. Never a
  # robots.txt Disallow: a blocked page is never fetched, so its noindex is never seen.
  pipeline :noindex do
    plug :put_noindex_header
  end

  defp put_noindex_header(conn, _opts), do: put_resp_header(conn, "x-robots-tag", "noindex")

  defp put_secure_browser_headers_and_csp(conn, _opts),
    do: put_secure_browser_headers(conn, Web.CSP.headers())

  scope "/api/v1", Web, host: "verify." do
    pipe_through [:verify_api, :noindex]

    get "/cards/:code", CardApiController, :show
  end

  scope "/", Web, host: "verify." do
    pipe_through [:verify, :noindex]

    # Before /:code, which would take /security.txt for a card code.
    get "/.well-known/security.txt", VerifyController, :security_txt
    get "/security.txt", VerifyController, :to_security_txt

    live_session :verify, session: {Web.VerifyLimit, :session, []} do
      live "/", VerifyLive
      # An organization's own start page, until it has its own verify host. Codes look
      # like K7Q4M-2XA9H, so "orgs" can't be one.
      live "/orgs/:slug", VerifyLive
      # Sample cards for demos (#854). "samples" has an L too.
      live "/samples", VerifySamplesLive
      live "/:code", VerifyLive
    end

    # Card images live here, on the public host with no session cookie. Google Wallet
    # objects hold the banner's URL.
    get "/:code/photo", MemberCardController, :photo
    get "/:code/banner", MemberCardController, :banner
    get "/*path", VerifyController, :to_app
  end

  # Apple Wallet calls these with JSON bodies and its own auth header: no session, no
  # CSRF token, and an Accept header of its own choosing.
  scope "/wallet/v1", Web do
    pipe_through :noindex

    post "/devices/:device/registrations/:pass_type/:serial", WalletController, :register
    delete "/devices/:device/registrations/:pass_type/:serial", WalletController, :unregister
    get "/devices/:device/registrations/:pass_type", WalletController, :serial_numbers
    get "/passes/:pass_type/:serial", WalletController, :pass
    post "/log", WalletController, :log
  end

  # Google Wallet's save and delete callbacks (#389), set on the pass class. Google signs
  # the body itself; no session or CSRF token.
  scope "/wallet/google", Web do
    pipe_through :noindex

    post "/", GoogleWalletController, :callback
  end

  # A mail app's one-click unsubscribe from a reminder (RFC 8058, #444): it posts with no
  # session or CSRF token. The signed token is the only access. Its page is the GET below.
  scope "/reminders", Web do
    pipe_through :noindex

    post "/:token", InvitationRemindersController, :unsubscribe
  end

  # Map images (Web.MapImage). Signed keys, no session: the style guide shows one too.
  scope "/maps", Web do
    pipe_through :noindex

    get "/:key", MapImageController, :show
  end

  # Try a demo for agents and scripts (#857, /agents.md): start one, or delete it by its
  # link. No session or CSRF token.
  scope "/api", Web do
    pipe_through [:api, :noindex]

    post "/demos", DemoApiController, :create
    delete "/demos/:token", DemoApiController, :delete
  end

  # The Outbox (docs/outbox.md): every email and text a dev server kept instead of
  # sending, login codes among them. Development only.
  if Application.compile_env(:sarduty, :dev_routes) do
    scope "/dev", Web do
      pipe_through :browser

      live_session :dev_outbox do
        live "/outbox", DevOutboxLive, :dev
        live "/outbox/:id", DevOutboxLive, :dev
      end

      get "/outbox/:id/attachments/:attachment_id", OutboxAttachmentController, :dev
    end
  end

  # URL rules are in docs/urls.md. Each top-level path here is listed in
  # test/web/router_test.exs, so a new one is added on purpose. Nothing fixed goes
  # directly under /teams/ or /orgs/: it would block a team or organization with that
  # name. That's why sign-up is /signup, not /teams/new.
  scope "/", Web do
    pipe_through :browser

    # The client IP rides in the session for sign-up's security events (Web.VerifyLimit).
    live_session :current_user_session,
      session: {Web.VerifyLimit, :session, []},
      on_mount: [{Web.UserAuth, :mount_current_path}, {Web.UserAuth, :mount_current_user}] do
      live "/", HomePageLive
      live "/terms", TermsLive
      live "/privacy", PrivacyLive
      live "/changelog", ChangelogLive
      live "/agents/reports", ReportLanguageLive
      live "/agents/id-cards", CardApiLive
      live "/agents/demo", DemoAgentsLive
      live "/agents", AgentsLive
      live "/signup", TeamSignupLive
      # Try a demo (#857): one button, and a name if they like.
      live "/demo", DemoLive
    end

    # The same pages as Markdown, for agents.
    get "/agents.md", MarkdownController, :agents
    get "/agents/reports.md", MarkdownController, :report_language
    get "/agents/id-cards.md", MarkdownController, :id_cards
    get "/agents/demo.md", MarkdownController, :demo
    get "/changelog.md", MarkdownController, :changelog
    get "/llms.txt", MarkdownController, :llms

    get "/.well-known/security.txt", SiteController, :security_txt
    get "/security.txt", SiteController, :to_security_txt
    get "/styles", StyleGuideController, :index
    get "/styles/:page", StyleGuideController, :show
    put "/theme", ThemeController, :update

    # Public, before the team scope: Google Wallet objects fetch these.
    get "/teams/:subdomain/logo", TeamController, :logo
    get "/orgs/:slug/logo", OrganizationController, :logo

    post "/login/code", UserSessionController, :request_code
    post "/login", UserSessionController, :create
    post "/login/passkey/options", PasskeySessionController, :options
    post "/login/passkey", PasskeySessionController, :create
    delete "/logout", UserSessionController, :delete
  end

  # A reminder email's links (#444): replying, and turning reminders off. An ID card
  # email's link (#952): the card's page, and its passes. An ask for a photo's link
  # (#1030). No login. The token is the
  # key, so they stay out of search.
  scope "/", Web do
    pipe_through [:browser, :noindex]

    live_session :token_link_session,
      session: {Web.VerifyLimit, :session, []},
      on_mount: [{Web.UserAuth, :mount_current_path}, {Web.UserAuth, :mount_current_user}] do
      live "/replies/:token", ReplyLinkLive
      live "/reminders/:token", InvitationRemindersLive
      live "/cards/:token", CardLinkLive
      # An ask for a photo's link (#1030): Change photo, for the member asked.
      live "/photos/:token", MemberPhotoFormLive
    end

    # The card page's badges: each builds its pass on the tap.
    get "/cards/:token/apple-wallet", CardLinkController, :apple_pass
    get "/cards/:token/google-wallet", CardLinkController, :google_pass
    # Its pictures of the card, and Print ID card (#973).
    get "/cards/:token/image", CardLinkController, :image
    get "/cards/:token/pdf", CardLinkController, :pdf

    # A demo's link (#857): logs in as its visitor, then builds it the first time.
    get "/demo/open/:token", DemoController, :open

    # Send reply on a reminder's reply page (#488).
    post "/replies/:token", ReplyLinkController, :create
    # Add to calendar on the reply page: the reply link's activity as an .ics file.
    get "/replies/:token/calendar", ActivityCalendarController, :reply
  end

  # Asking for a login code and entering it. Someone already logged in goes to their team
  # instead.
  scope "/", Web do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    live_session :login_session,
      on_mount: [{Web.UserAuth, :mount_current_path}, {Web.UserAuth, :mount_current_user}] do
      live "/login", UserLoginLive, :new
      live "/login/code", UserLoginCodeLive, :new
    end
  end

  # The plug runs on the first page load, so a logged-out visit remembers the page and
  # logging in returns to it. The on_mount checks cover live navigation.
  scope "/", Web do
    pipe_through [:browser, :require_authenticated_user]

    # The client IP rides in the session for account settings' passkey events.
    live_session :require_authenticated_user_session,
      session: {Web.VerifyLimit, :session, []},
      on_mount: [{Web.UserAuth, :mount_current_path}, {Web.UserAuth, :ensure_authenticated}] do
      live "/account", AccountLive
      # Builds a visitor's demo the first time its link logs them in (#857).
      live "/demo/building", DemoBuildLive
    end

    live_session :require_admin_session,
      on_mount: [
        {Web.UserAuth, :mount_current_path},
        {Web.UserAuth, :ensure_authenticated},
        {Web.UserAuth, :ensure_admin}
      ] do
      live "/admin", AdminDashboardLive
      live "/admin/teams/:id", Admin.TeamLive
      live "/admin/admins", Admin.AdminCollectionLive
      live "/admin/events", Admin.EventCollectionLive
      live "/admin/ai", Admin.AILive
      live "/admin/orgs", Admin.OrganizationCollectionLive
      live "/admin/orgs/new", Admin.OrganizationNewLive
      live "/admin/integrations", Admin.IntegrationsLive
      # Staging's (App.Staging); a 404 elsewhere.
      live "/admin/outbox", DevOutboxLive, :staging
      live "/admin/outbox/:id", DevOutboxLive, :staging
    end

    scope "/admin" do
      pipe_through :require_admin
      get "/outbox/:id/attachments/:attachment_id", OutboxAttachmentController, :staging
    end

    # The Wallet and Typst tests on Adminland › Integrations (#789): downloads and a
    # redirect to Google, which a LiveView can't send.
    scope "/admin/integrations" do
      pipe_through :require_admin
      get "/apple-pass", Admin.IntegrationPassController, :apple_pass
      get "/google-pass", Admin.IntegrationPassController, :google_pass
      get "/typst-letter", Admin.IntegrationPassController, :typst_letter
    end

    # An organization's space (#512): its organization admins and SAR Duty admins. Its
    # pages show each team's totals, never its people. The verify host's own /orgs/:slug
    # is in the host-matched scope above, so it never reaches here.
    live_session :org_session,
      on_mount: [
        {Web.UserAuth, :mount_current_path},
        {Web.UserAuth, :ensure_authenticated},
        {Web.UserAuth, :ensure_org_access}
      ] do
      live "/orgs/:slug", Org.TeamCollectionLive
      live "/orgs/:slug/teams/new", Org.TeamNewLive
      live "/orgs/:slug/teams/:subdomain", Org.TeamLive
      live "/orgs/:slug/settings", Org.SettingsLive
      live "/orgs/:slug/settings/admins", Org.AdminsLive
      live "/orgs/:slug/settings/hours-tags", Org.HoursTagsLive
      live "/orgs/:slug/settings/fields", Org.FieldsLive
      live "/orgs/:slug/settings/fields/:id", Org.FieldLive
      # The same pages as a team's own forms (#1083), under /teams/:subdomain/forms.
      live "/orgs/:slug/forms", FormCollectionLive
      live "/orgs/:slug/forms/new", FormStartLive
      live "/orgs/:slug/forms/:id", FormLive
      live "/orgs/:slug/forms/:id/edit", FormChangeLive
    end

    # A form's page and a try on Coast Range SAR (#950): PDFs, which a LiveView can't send.
    scope "/orgs/:slug/forms/:id" do
      pipe_through :require_org_access
      get "/page", FormController, :page
      get "/try", FormController, :try
    end

    # Every team page, in one live_session so moving between them doesn't reload (#406).
    # Each page says who opens it: team admins unless it says otherwise (Web), and a
    # member's own pages, /me, only the member. test/web/router_test.exs lists what
    # members reach.
    live_session :team_session,
      session: {Web.VerifyLimit, :session, []},
      on_mount: [
        {Web.UserAuth, :mount_current_path},
        {Web.UserAuth, :ensure_authenticated},
        {Web.UserAuth, :ensure_team_access}
      ] do
      live "/teams/:subdomain", TeamDashboardLive
      live "/teams/:subdomain/activities", ActivityCollectionLive
      # Teams print a QR code of this one (#475), so it can't move: docs/urls.md.
      live "/teams/:subdomain/take-attendance", TakeAttendanceLive
      live "/teams/:subdomain/activities/new", ActivityFormLive, :new
      live "/teams/:subdomain/activities/calendar", ActivityCalendarLive
      live "/teams/:subdomain/activities/:id", ActivityLive, :overview
      live "/teams/:subdomain/activities/:id/members", ActivityMembersLive, :members
      live "/teams/:subdomain/activities/:id/members/ask", ActivityMembersLive, :ask
      live "/teams/:subdomain/activities/:id/members/update", ActivityMembersLive, :update
      live "/teams/:subdomain/activities/:id/members/remove", ActivityMembersLive, :remove
      live "/teams/:subdomain/activities/:id/edit", ActivityFormLive, :edit
      live "/teams/:subdomain/activities/:id/travel", ActivityTravelLive, :travel
      live "/teams/:subdomain/activities/:id/history", ActivityHistoryLive, :history
      live "/teams/:subdomain/activities/:id/attendance", ActivityAttendanceLive
      live "/teams/:subdomain/activities/:id/take-attendance", ActivityTakeAttendanceLive
      live "/teams/:subdomain/activities/:id/equipment", ActivityLive, :equipment
      live "/teams/:subdomain/activities/:id/fields", ActivityLive, :fields
      live "/teams/:subdomain/activities/:id/fields/edit", CustomFieldsFormLive, :activity
      live "/teams/:subdomain/activities/:id/equipment/add", ActivityEquipmentLive
      live "/teams/:subdomain/activities/:id/templates", ActivityTemplateLive
      live "/teams/:subdomain/activities/:id/members/add", ActivityAddMembersLive
      live "/teams/:subdomain/activities/:id/tags", ActivityTagsLive
      live "/teams/:subdomain/activities/:id/forms", ActivityFormsLive, :forms
      live "/teams/:subdomain/activities/:id/forms/:form_id", ActivityOrgFormLive
      # Its preview before Publish keeps it (#970).
      live "/teams/:subdomain/activities/:id/forms/:form_id/publish",
           ActivityOrgFormLive,
           :publish

      # The task leader signs it there when a team admin asked (#993); members reach it.
      live "/teams/:subdomain/activities/:id/forms/:form_id/sign", SignFormLive

      # An activity's files (#1184): the tab, where they're added, and each file's own
      # page, which members open too.
      live "/teams/:subdomain/activities/:id/files", ActivityLive, :files
      live "/teams/:subdomain/activities/:id/files/:file_id", ActivityFileLive

      live "/teams/:subdomain/templates", TemplateCollectionLive
      live "/teams/:subdomain/templates/new", TemplateFormLive, :new
      live "/teams/:subdomain/templates/:id", TemplateLive
      live "/teams/:subdomain/templates/:id/edit", TemplateFormLive, :edit
      live "/teams/:subdomain/templates/:id/items/edit", TemplateFormLive, :items
      live "/teams/:subdomain/templates/:id/tags/edit", TemplateFormLive, :tags
      live "/teams/:subdomain/templates/:id/groups/edit", TemplateFormLive, :groups
      live "/teams/:subdomain/templates/:id/fields/edit", TemplateFormLive, :fields
      live "/teams/:subdomain/equipment", EquipmentCollectionLive
      live "/teams/:subdomain/equipment/new", EquipmentItemFormLive, :new
      live "/teams/:subdomain/equipment/labels", EquipmentLabelsLive
      live "/teams/:subdomain/equipment/batches/new", EquipmentBatchNewLive
      live "/teams/:subdomain/equipment/batches/:batch_id", EquipmentBatchLive, :start

      live "/teams/:subdomain/equipment/batches/:batch_id/items/new",
           EquipmentBatchItemFormLive,
           :new

      live "/teams/:subdomain/equipment/batches/:batch_id/items/:id", EquipmentBatchLive, :draft

      live "/teams/:subdomain/equipment/batches/:batch_id/items/:id/edit",
           EquipmentBatchItemFormLive,
           :edit

      live "/teams/:subdomain/equipment/batches/:batch_id/existing/:id",
           EquipmentBatchLive,
           :existing

      live "/teams/:subdomain/equipment/batches/:batch_id/scan", EquipmentBatchScanLive
      live "/teams/:subdomain/equipment/batches/:batch_id/scan-more", EquipmentBatchRunLive

      live "/teams/:subdomain/equipment/batches/:batch_id/categories",
           EquipmentBatchCategoriesLive

      live "/teams/:subdomain/equipment/batches/:batch_id/review", EquipmentBatchReviewLive
      live "/teams/:subdomain/equipment/batches/:batch_id/results", EquipmentBatchResultsLive
      live "/teams/:subdomain/equipment/settings", EquipmentSettingsLive, :brands
      live "/teams/:subdomain/equipment/settings/places", EquipmentSettingsLive, :places
      live "/teams/:subdomain/equipment/settings/categories", EquipmentSettingsLive, :categories
      live "/teams/:subdomain/equipment/brands/:id", EquipmentBrandLive
      live "/teams/:subdomain/equipment/brands/:id/edit", EquipmentBrandFormLive, :brand
      live "/teams/:subdomain/equipment/models/:id", EquipmentModelLive, :items
      live "/teams/:subdomain/equipment/models/:id/files", EquipmentModelLive, :files
      live "/teams/:subdomain/equipment/models/:id/edit", EquipmentBrandFormLive, :model
      live "/teams/:subdomain/equipment/models/:id/files/:file_id", EquipmentModelFileLive
      live "/teams/:subdomain/equipment/places/:id", EquipmentPlaceLive, :place
      live "/teams/:subdomain/equipment/places/:id/edit", EquipmentNameFormLive, :place
      live "/teams/:subdomain/equipment/categories/new", EquipmentNameFormLive, :new_category
      live "/teams/:subdomain/equipment/categories/:id", EquipmentPlaceLive, :category
      live "/teams/:subdomain/equipment/categories/:id/edit", EquipmentNameFormLive, :category
      live "/teams/:subdomain/equipment/:id", EquipmentItemLive, :activities
      live "/teams/:subdomain/equipment/:id/fields", EquipmentItemLive, :fields
      live "/teams/:subdomain/equipment/:id/fields/edit", CustomFieldsFormLive, :equipment
      # An item's files (#1184 Part 3), its own and its model's: the tab, where they're
      # added, and each file's page, which members open too.
      live "/teams/:subdomain/equipment/:id/files", EquipmentItemLive, :files
      live "/teams/:subdomain/equipment/:id/checks", EquipmentItemLive, :checks
      live "/teams/:subdomain/equipment/:id/checks/new", CheckRunLive
      live "/teams/:subdomain/equipment/:id/checks/:check_id", CheckLive
      live "/teams/:subdomain/equipment/:id/files/:file_id", EquipmentFileLive
      live "/teams/:subdomain/equipment/:id/edit", EquipmentItemFormLive, :edit
      live "/teams/:subdomain/equipment/:id/retire", EquipmentRetireLive
      live "/teams/:subdomain/equipment/:id/history", EquipmentItemLive, :history
      live "/teams/:subdomain/members", MemberCollectionLive
      live "/teams/:subdomain/members/new", MemberFormLive, :new
      live "/teams/:subdomain/members/:id", MemberLive
      live "/teams/:subdomain/members/:id/edit", MemberFormLive, :edit
      live "/teams/:subdomain/members/:id/photo", MemberPhotoLive
      live "/teams/:subdomain/members/:id/groups", MemberGroupsLive
      live "/teams/:subdomain/members/:id/chores", MemberChoresLive
      live "/teams/:subdomain/members/:id/equipment", MemberEquipmentLive
      live "/teams/:subdomain/members/:id/qualifications", MemberQualificationsLive
      live "/teams/:subdomain/members/:id/standing", MemberStandingLive
      live "/teams/:subdomain/members/:id/standing/away/new", MemberStandingFormLive, :away

      live "/teams/:subdomain/members/:id/standing/check-ins/new",
           MemberStandingFormLive,
           :check_in

      live "/teams/:subdomain/members/:id/card", MemberCardLive
      live "/teams/:subdomain/members/:id/fields", MemberFieldsLive
      live "/teams/:subdomain/members/:id/fields/edit", CustomFieldsFormLive, :member
      live "/teams/:subdomain/members/:id/history", MemberHistoryLive
      live "/teams/:subdomain/reports", ReportCollectionLive
      live "/teams/:subdomain/reports/new", ReportFormLive, :new
      live "/teams/:subdomain/reports/:id", ReportLive
      live "/teams/:subdomain/reports/:id/edit", ReportFormLive, :edit
      live "/teams/:subdomain/reports/:id/history", ReportHistoryLive
      live "/teams/:subdomain/groups", GroupCollectionLive
      live "/teams/:subdomain/groups/new", TitledRecordFormLive, :new_group
      live "/teams/:subdomain/groups/:id", GroupLive
      live "/teams/:subdomain/groups/:id/edit", TitledRecordFormLive, :edit_group
      live "/teams/:subdomain/groups/:id/review", GroupReviewLive
      live "/teams/:subdomain/groups/:id/rules/:rule_id", GroupRuleLive
      live "/teams/:subdomain/qualifications", QualificationCollectionLive
      live "/teams/:subdomain/endorsements", EndorsementCollectionLive
      live "/teams/:subdomain/endorsements/new", EndorsementFormLive, :new
      live "/teams/:subdomain/endorsements/:id", EndorsementFormLive, :edit
      live "/teams/:subdomain/qualifications/new", TitledRecordFormLive, :new_qualification
      live "/teams/:subdomain/qualifications/:id", QualificationLive
      live "/teams/:subdomain/qualifications/:id/edit", TitledRecordFormLive, :edit_qualification

      live "/teams/:subdomain/milestones", MilestoneCollectionLive
      live "/teams/:subdomain/certificates", CertificateCollectionLive
      live "/teams/:subdomain/certificates/new", CertificateFormLive, :new
      live "/teams/:subdomain/certificates/:id", CertificateLive
      live "/teams/:subdomain/certificates/:id/edit", CertificateFormLive, :edit
      live "/teams/:subdomain/checks", CheckCollectionLive
      live "/teams/:subdomain/checks/new", ChecklistFormLive, :new
      live "/teams/:subdomain/checks/:id", ChecklistLive
      live "/teams/:subdomain/checks/:id/edit", ChecklistFormLive, :edit
      live "/teams/:subdomain/chores", ChoreCollectionLive
      live "/teams/:subdomain/chores/new", ChoreFormLive, :new
      live "/teams/:subdomain/whiteboard", WhiteboardLive
      live "/teams/:subdomain/whiteboard/new", WhiteboardNoteFormLive, :new
      live "/teams/:subdomain/whiteboard/:id/edit", WhiteboardNoteFormLive, :edit
      live "/teams/:subdomain/safety-reports", SafetyReportCollectionLive
      live "/teams/:subdomain/safety-reports/new", SafetyReportFormLive, :new
      live "/teams/:subdomain/safety-reports/:id", SafetyReportLive
      live "/teams/:subdomain/safety-reports/:id/edit", SafetyReportFormLive, :edit
      live "/teams/:subdomain/chores/:id", ChoreLive
      live "/teams/:subdomain/chores/:id/edit", ChoreFormLive, :edit
      live "/teams/:subdomain/tax-credit-letters", TaxCreditLetterCollectionLive
      # A member's letter for a year, sent or not (#970).
      live "/teams/:subdomain/tax-credit-letters/:year/members/:id", TaxCreditLetterLive
      live "/teams/:subdomain/settings", Settings.TeamLive
      live "/teams/:subdomain/settings/edit", Settings.TeamFormLive
      live "/teams/:subdomain/settings/notifications", Settings.NotificationsLive
      live "/teams/:subdomain/settings/notifications/:kind", Settings.NotificationLive
      live "/teams/:subdomain/settings/logo", Settings.TeamLogoLive
      live "/teams/:subdomain/settings/admins", Settings.AdminsLive
      live "/teams/:subdomain/settings/access-key", Settings.AccessKeyLive
      live "/teams/:subdomain/settings/members", Settings.MembersLive
      live "/teams/:subdomain/settings/fields", Settings.FieldsLive
      live "/teams/:subdomain/settings/fields/new", Settings.FieldFormLive, :new
      live "/teams/:subdomain/settings/fields/order", Settings.FieldOrderLive
      # The team's own field values, from General (#1056 step 5).
      live "/teams/:subdomain/settings/fields/edit", CustomFieldsFormLive, :team
      live "/teams/:subdomain/settings/fields/:id", Settings.FieldLive
      live "/teams/:subdomain/settings/fields/:id/edit", Settings.FieldFormLive, :edit
      # A team's own forms (#1083), a Team settings tab while SAR Duty has team forms on.
      live "/teams/:subdomain/settings/forms", FormCollectionLive
      live "/teams/:subdomain/settings/forms/new", FormStartLive
      live "/teams/:subdomain/settings/forms/:id", FormLive
      # Change form writes it with AI writing (#1089), from the agency's PDF.
      live "/teams/:subdomain/settings/forms/:id/edit", FormChangeLive
      live "/teams/:subdomain/settings/features", Settings.FeaturesLive
      live "/teams/:subdomain/settings/signer", Settings.SignerLive
      live "/teams/:subdomain/settings/hours-tags", Settings.HoursTagsLive
      live "/teams/:subdomain/settings/places", Settings.PlaceCollectionLive
      live "/teams/:subdomain/settings/places/new", Settings.PlaceFormLive, :new
      live "/teams/:subdomain/settings/places/:id", Settings.PlaceFormLive, :edit
      live "/teams/:subdomain/settings/chore-categories", Settings.ChoreCategoryCollectionLive
      live "/teams/:subdomain/settings/chore-categories/new", Settings.ChoreCategoryFormLive, :new

      live "/teams/:subdomain/settings/chore-categories/:id",
           Settings.ChoreCategoryFormLive,
           :edit

      live "/teams/:subdomain/settings/safety-reports", Settings.SafetyReportsLive
      live "/teams/:subdomain/help", HelpLive
      # A Try a demo team's Outbox (#857): the email it kept instead of sending.
      live "/teams/:subdomain/outbox", OutboxLive
      live "/teams/:subdomain/outbox/:id", OutboxLive
      live "/teams/:subdomain/me", MeLive
      live "/teams/:subdomain/me/activities", MeActivitiesLive
      live "/teams/:subdomain/me/mobile", MeMobileLive
      live "/teams/:subdomain/me/address", MeAddressLive
      live "/teams/:subdomain/me/emergency-contacts", MeEmergencyContactsLive
      live "/teams/:subdomain/me/fields", MeFieldsLive
      # A member's own photo (#1029), which waits for a team admin.
      live "/teams/:subdomain/me/photo", MePhotoLive
    end

    # A member's own downloads (#156). The member is always the person logged in.
    scope "/teams/:subdomain/me" do
      pipe_through :require_team_member

      get "/card/apple-wallet", MeController, :apple_pass
      get "/card/google-wallet", MeController, :google_pass
      get "/tax-credit-letters/:id/pdf", MeController, :tax_credit_letter
      get "/qualifications/:id/certificate", MeController, :certificate
    end

    # Team routes members reach too, like a LiveView with access: :team. A member's photo,
    # square or original, is the same photo members already see on member pages.
    scope "/teams/:subdomain" do
      pipe_through :require_team_access

      get "/activities/:id/calendar", ActivityCalendarController, :show
      get "/members/:id/image", MemberController, :image
      get "/members/:id/image/original", MemberController, :original_image
      get "/certificates/:id/file", CertificateController, :file
      get "/members/:id/photo/waiting", MemberPhotoController, :waiting
      get "/safety-reports/:id/files/:file_id", SafetyReportController, :file
      get "/safety-reports/:id/documents/:document_id", SafetyReportController, :document
      # A file on an activity (#1184), for whoever sees it (RecordFile.find_visible!/4).
      get "/activities/:id/files/:file_id/file", RecordFileController, :file
      # A file on an equipment item, its own or its model's (find_visible_on_item!/4).
      get "/equipment/:id/files/:file_id/file", RecordFileController, :item_file
      get "/equipment/models/:id/files/:file_id/file", RecordFileController, :model_file
      get "/equipment/:id/problems/:problem_id/photo", EquipmentProblemController, :photo
      get "/equipment/batches/:batch_id/photos/:id", EquipmentBatchPhotoController, :show
    end

    scope "/teams/:subdomain" do
      pipe_through :require_authorized_team_subdomain

      get "/members/:id/certificates/:award_id", MemberController, :certificate
      get "/settings/logo/original", TeamController, :original_logo
      get "/tax-credit-letters/:year/members/:id/draft.png", TaxCreditLetterController, :draft
      # An organization's form on an activity (#950): posts its answers, gets the PDF.
      post "/activities/:id/forms/:form_id/pdf", ActivityFormPDFController, :create
      # A team's own form's page and a try on one of its activities (#1083).
      get "/settings/forms/:id/page", FormController, :page
      get "/settings/forms/:id/try", FormController, :try
      # A published PDF as it was saved, current or not (#970).
      get "/pdfs/:id", PublishedPDFController, :show
      get "/pdfs/:id/preview.png", PublishedPDFController, :preview
      get "/reports/:id/csv", ReportController, :csv
      # Checklist stickers (#407): Print stickers on Checks, Print sticker on an item.
      get "/checks/stickers/pdf", CheckStickerController, :index
      get "/equipment/:id/sticker/pdf", CheckStickerController, :item
      # Item labels (#1224): a run's sheet, on Print labels.
      get "/equipment/labels/:id/pdf", EquipmentLabelController, :pdf
      post "/members/:id/view-as", ViewAsController, :create
      delete "/view-as", ViewAsController, :delete
      # Delete this demo, on a Try a demo team's banner (#857).
      delete "/demo", DemoController, :delete
      # A file an email in a demo's Outbox carried, such as a tax credit letter (#857).
      get "/outbox/:id/attachments/:attachment_id", OutboxAttachmentController, :show
    end
  end
end

defmodule Web.ActivityOrgFormLiveTest do
  # An organization's form on Coast Range SAR's activities (#950). Not async: the cast is
  # about 1,100 rows, and their insert is slow (Web.MockupSeedTest).
  use Web.ConnCase, async: false

  import App.DataFixtures
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias App.Model.FormAnswer
  alias App.Model.PublishedPDF
  alias App.Model.SignRequest
  alias App.Operation.PublishDocument
  alias App.Repo
  alias App.ViewData.Search
  alias Web.MockupSeed

  # The test form, reading BCSARA's Agency File # too, which Missing hiker leaves empty.
  @text "test/support/fixtures/forms/task_report.txt"
        |> File.read!()
        |> String.replace(
          "`People helped`\n  from activities",
          "`People helped`, `Agency File #`\n  from activities"
        )
  @page_source File.read!("test/support/fixtures/forms/task_report_page.typ")

  setup_all do
    {:ok, page} = Service.Typst.compile(@page_source)
    %{page: page}
  end

  setup %{page: page} do
    cast = MockupSeed.team()

    organization =
      organization_fixture([cast.team], %{
        name: "Western Search and Rescue Association",
        short_name: "WESARA"
      })

    form = form_fixture(organization, %{text: @text, page: page, state: :testing})

    %{
      cast: cast,
      form: form,
      hiker: MockupSeed.activity(cast, "Missing hiker"),
      training: MockupSeed.activity(cast, "Rope rescue training")
    }
  end

  defp form_path(activity, form),
    do: ~p"/teams/coastrange/activities/#{activity.id}/forms/#{form.id}"

  defp forms_path(activity), do: ~p"/teams/coastrange/activities/#{activity.id}/forms"

  describe "the Forms tab" do
    test "lists each form that's on and shows on the activity, for team admins", ctx do
      %{cast: cast, form: form, hiker: hiker, training: training} = ctx
      conn = log_in_user(build_conn(), cast.alex)

      {:ok, lv, _html} = live(conn, ~p"/teams/coastrange/activities/#{hiker.id}")
      assert has_element?(lv, "nav a[href='#{forms_path(hiker)}']", "Forms")
      # Its one home is the tab: the sidebar has no list.
      refute has_element?(lv, "#activity-forms")

      {:ok, lv, _html} = live(conn, forms_path(hiker))
      assert has_element?(lv, "#activity-form-#{form.id}[href='#{form_path(hiker, form)}']")
      assert has_element?(lv, "#activity-forms-#{form.id}", "A made-up agency's task report")
      assert has_element?(lv, "#activity-form-#{form.id}-state", "Testing")
      refute has_element?(lv, "#activity-form-#{form.id}-pdf")
      assert page_title(lv) =~ "Missing hiker · Forms"

      # An exercise isn't an incident, so the form's where leaves it out.
      {:ok, lv, _html} = live(conn, ~p"/teams/coastrange/activities/#{training.id}")
      refute has_element?(lv, "nav a[href='#{forms_path(training)}']")
    end

    test "a form's page links back to the tab", %{cast: cast, hiker: hiker, form: form} do
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      assert has_element?(lv, "ol.breadcrumbs a[href='#{forms_path(hiker)}']", "Forms")
    end

    test "members never see them", %{cast: cast, hiker: hiker, form: form} do
      conn = log_in_user(build_conn(), cast.cameron)

      {:ok, lv, _html} = live(conn, ~p"/teams/coastrange/activities/#{hiker.id}")
      refute has_element?(lv, "nav a[href='#{forms_path(hiker)}']")

      assert_raise Web.Status.NotFound, fn -> live(conn, forms_path(hiker)) end
      assert_raise Web.Status.NotFound, fn -> live(conn, form_path(hiker, form)) end
    end

    test "a form turned off shows nowhere", %{cast: cast, hiker: hiker, form: form} do
      Repo.update_all(App.Model.Form, set: [state: :off])
      conn = log_in_user(build_conn(), cast.alex)

      {:ok, lv, _html} = live(conn, ~p"/teams/coastrange/activities/#{hiker.id}")
      refute has_element?(lv, "nav a[href='#{forms_path(hiker)}']")

      assert_raise Web.Status.NotFound, fn -> live(conn, form_path(hiker, form)) end
    end
  end

  describe "a team's own form (#1083)" do
    setup %{cast: cast, page: page} do
      own = form_fixture(cast.team, %{name: "Debrief", text: @text, page: page, state: :on})
      %{own: own}
    end

    defp team_forms(team, enabled),
      do: team |> Ecto.Changeset.change(forms_enabled: enabled) |> Repo.update!()

    test "shows with its organization's while team forms are on, and publishes", ctx do
      %{cast: cast, hiker: hiker, form: form, own: own} = ctx
      team_forms(cast.team, true)
      conn = log_in_user(build_conn(), cast.alex)

      {:ok, tab, _html} = live(conn, forms_path(hiker))
      assert has_element?(tab, "#activity-form-#{own.id}", "Debrief")
      assert has_element?(tab, "#activity-form-#{form.id}")

      {:ok, lv, _html} = live(conn, form_path(hiker, own))

      lv
      |> form("#org-form-answers", answers: %{"leader" => "Alex Chen", "injured" => "0"})
      |> render_change()

      lv |> element("#org-form-publish") |> render_click()
      render_async(lv, 5_000)
      lv |> element("#publish-confirm") |> render_click()

      assert %PublishedPDF{form_id: form_id} =
               PublishedPDF |> order_by(desc: :id) |> limit(1) |> Repo.one!()

      assert form_id == own.id
    end

    test "is found nowhere while team forms are off", %{cast: cast, hiker: hiker, own: own} do
      conn = log_in_user(build_conn(), cast.alex)

      {:ok, tab, _html} = live(conn, forms_path(hiker))
      refute has_element?(tab, "#activity-form-#{own.id}")
      assert_raise Web.Status.NotFound, fn -> live(conn, form_path(hiker, own)) end
    end
  end

  describe "the form's page" do
    test "shows what SAR Duty filled in, and links each empty field to Change fields", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))

      assert has_element?(lv, "h1", "Task report for Missing hiker")
      assert has_element?(lv, "#org-form-filled-table-task-title", "Missing hiker")
      assert has_element?(lv, "#org-form-filled-table-task-ref-id", hiker.ref_id)

      assert has_element?(lv, "#org-form-missing", "1 value this form reads is empty.")

      assert has_element?(
               lv,
               ~s(#org-form-missing-table-task-Agency-File a[href="/teams/coastrange/activities/#{hiker.id}/fields/edit"]),
               "Change fields"
             )
    end

    test "keeps each answer that reads as it changes, and shows what's wrong", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))

      # Injured starts at its default, and ERR attached at its choice.
      assert has_element?(lv, ~s(#org-form-answer-injured[value="0"]))

      lv
      |> form("#org-form-answers",
        answers: %{"leader" => "Alex Chen", "injured" => "a few", "err" => "Yes"}
      )
      |> render_change()

      assert has_element?(lv, "#org-form-questions", "Enter a number, such as 3.")
      assert FormAnswer.for_activity(hiker) == %{"leader" => "Alex Chen", "err" => "Yes"}

      lv |> form("#org-form-answers", answers: %{"injured" => "2"}) |> render_change()
      refute has_element?(lv, "#org-form-questions", "Enter a number")
      assert FormAnswer.for_activity(hiker)["injured"] == "2"
    end

    test "the task leader starts from the team's last answer", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      kayakers = MockupSeed.activity(cast, "Overdue kayakers")

      Repo.insert!(%FormAnswer{
        team_id: cast.team.id,
        activity_id: kayakers.id,
        name: "leader",
        value: "Harper Nguyen"
      })

      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      assert has_element?(lv, ~s(#org-form-answer-leader[value="Harper Nguyen"]))
    end
  end

  describe "a row for each person" do
    setup %{form: form} do
      organization = Repo.get!(App.Model.Organization, form.organization_id)

      supplement =
        form_fixture(organization, %{
          name: "Expense reimbursement request supplement",
          text: File.read!("priv/forms/bcsara/supplement.txt"),
          page: File.read!("priv/forms/bcsara/supplement.pdf"),
          state: :testing
        })

      %{supplement: supplement}
    end

    defp member_key(cast, name) do
      id =
        App.Model.Member
        |> where(team_id: ^cast.team.id, name: ^name)
        |> select([m], m.id)
        |> Repo.one!()

      "member:#{id}"
    end

    test "shows each person's answers and total, and the total follows them", ctx do
      %{cast: cast, supplement: supplement} = ctx
      kayakers = MockupSeed.activity(cast, "Overdue kayakers")
      alex = member_key(cast, "Alex Chen")
      dom = String.replace(alex, ":", "-")

      {:ok, lv, _html} =
        live(log_in_user(build_conn(), cast.alex), form_path(kayakers, supplement))

      assert has_element?(lv, "#org-form-rows-people", "Leave Meals provided blank to use")
      assert has_element?(lv, "#org-form-row-#{dom}", "Alex Chen")
      assert has_element?(lv, ~s(#org-form-answer-on_task-#{dom} option[selected][value="Yes"]))
      assert has_element?(lv, ~s(#org-form-answer-meals_given-#{dom}[placeholder="0"]))
      # 22 km at $0.67, 2 meals, and a day's equipment.
      assert has_element?(lv, "#org-form-total-#{dom}", "$69.74")

      # Meals for everyone reach each row left blank.
      lv |> form("#org-form-answers", answers: %{"meals_provided" => "2"}) |> render_change()
      assert has_element?(lv, ~s(#org-form-answer-meals_given-#{dom}[placeholder="2"]))
      assert has_element?(lv, "#org-form-total-#{dom}", "$39.74")

      lv
      |> form("#org-form-answers", answers: %{"on_task" => %{alex => "No"}})
      |> render_change()

      assert has_element?(lv, "#org-form-total-#{dom}", "$14.74")

      # Only what differs from the default is kept.
      assert FormAnswer.for_activity(kayakers) == %{
               "meals_provided" => "2",
               "on_task" => %{alex => "No"}
             }
    end

    test "says what's wrong with a row's answer", ctx do
      %{cast: cast, supplement: supplement} = ctx
      kayakers = MockupSeed.activity(cast, "Overdue kayakers")
      alex = member_key(cast, "Alex Chen")

      {:ok, lv, _html} =
        live(log_in_user(build_conn(), cast.alex), form_path(kayakers, supplement))

      lv
      |> form("#org-form-answers", answers: %{"meals_given" => %{alex => "lots"}})
      |> render_change()

      assert has_element?(
               lv,
               "#org-form-row-#{String.replace(alex, ":", "-")}",
               "Enter a number, such as 3."
             )

      refute kayakers |> FormAnswer.for_activity() |> Map.has_key?("meals_given")
    end

    test "Download draft PDF prints each person's row", ctx do
      %{cast: cast, supplement: supplement} = ctx
      kayakers = MockupSeed.activity(cast, "Overdue kayakers")
      alex = member_key(cast, "Alex Chen")
      conn = log_in_user(build_conn(), cast.alex)
      answers = %{"meals_provided" => "1", "on_task" => %{alex => "No"}}

      conn = post(conn, form_path(kayakers, supplement) <> "/pdf", %{"answers" => answers})
      assert "%PDF" <> _ = conn.resp_body
      assert FormAnswer.for_activity(kayakers)["on_task"] == %{alex => "No"}
    end
  end

  # BCSARA's Task report puts a long Details of Task on an attached page, and its page
  # says so under the description, from its length (#993).
  describe "a long Details of Task" do
    test "says it goes on an attached page", %{cast: cast, hiker: hiker, form: form} do
      organization = Repo.get!(App.Model.Organization, form.organization_id)

      task_report =
        form_fixture(organization, %{
          name: "EMBC Task Report Form",
          text: File.read!("priv/forms/bcsara/task_report.txt"),
          page: File.read!("priv/forms/bcsara/task_report.pdf"),
          state: :testing
        })

      conn = log_in_user(build_conn(), cast.alex)
      {:ok, lv, _html} = live(conn, form_path(hiker, task_report))
      refute has_element?(lv, "#org-form-attached-task-description")

      long = String.duplicate("Teams searched the north ridge and the creek drainage. ", 26)
      App.Model.Activity |> where(id: ^hiker.id) |> Repo.update_all(set: [description: long])

      {:ok, lv, _html} = live(conn, form_path(hiker, task_report))

      assert has_element?(
               lv,
               "#org-form-filled-table-task-description #org-form-attached-task-description",
               "Too long for its 10 lines, so it goes on an attached page."
             )

      refute has_element?(lv, "[id^=org-form-attached-task-Equipment]")
    end
  end

  describe "the Expense reimbursement request" do
    setup %{form: form} do
      organization = Repo.get!(App.Model.Organization, form.organization_id)

      request =
        form_fixture(organization, %{
          name: "Expense reimbursement request",
          text: File.read!("priv/forms/bcsara/expense_request.txt"),
          page: nil,
          state: :testing
        })

      %{request: request}
    end

    test "shows each equipment use's total, and links an empty city to its settings", ctx do
      %{cast: cast, request: request} = ctx
      kayakers = MockupSeed.activity(cast, "Overdue kayakers")
      Repo.update_all(App.Model.Team, set: [city: nil])

      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(kayakers, request))

      truck = App.Model.EquipmentItem |> where(title: "Truck 1") |> Repo.one!()

      assert has_element?(
               lv,
               "#org-form-rows-equipment #org-form-row-item-#{truck.id}",
               "Truck 1"
             )

      assert lv |> element("#org-form-total-item-#{truck.id}") |> render() =~ ~r/\$\d+\.\d\d/

      assert has_element?(
               lv,
               ~s(#org-form-missing-table-team-city a[href="/teams/coastrange/settings/edit"]),
               "Team settings"
             )
    end

    test "Download draft PDF prints it with no page", ctx do
      %{cast: cast, request: request} = ctx
      kayakers = MockupSeed.activity(cast, "Overdue kayakers")
      conn = log_in_user(build_conn(), cast.alex)

      conn = post(conn, form_path(kayakers, request) <> "/pdf", %{"answers" => %{"misc" => "40"}})
      assert "%PDF" <> _ = conn.resp_body
      assert FormAnswer.for_activity(kayakers)["misc"] == "40"
    end

    # Never the team's letter signer (#995): whoever publishes it signs it, and a draft
    # is never signed (#993).
    test "is signed when it's published, never as a draft", ctx do
      %{cast: cast, request: request} = ctx
      kayakers = MockupSeed.activity(cast, "Overdue kayakers")
      team = Repo.reload!(cast.team)
      conn = log_in_user(build_conn(), cast.alex)

      draft = conn |> post(form_path(kayakers, request) <> "/pdf", %{}) |> response(200)

      request = request |> Ecto.Changeset.change(state: :on) |> Repo.update!()
      now = DateTime.utc_now()

      {:ok, pdf} =
        PublishDocument.call(team, request, kayakers, cast.alex, nil, now)

      published = PublishedPDF.attachment(pdf).content
      # The draft's one picture is its DRAFT mark; the published one has none, and only
      # it is signed in a script.
      assert images(draft) == 1
      assert images(published) == 0
      refute draft =~ "DancingScript"
      assert published =~ "DancingScript"
      assert pdf.signed_by == "Alex Chen"
    end
  end

  # Pictures on the page, less each one's alpha channel, a second image.
  defp images(pdf), do: count(pdf, "/Subtype/Image") - count(pdf, "/SMask")
  defp count(content, pattern), do: length(String.split(content, pattern)) - 1

  describe "Download draft PDF" do
    test "keeps the answers and saves no PDF: it's a draft", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      conn = log_in_user(build_conn(), cast.alex)
      path = form_path(hiker, form) <> "/pdf"
      answers = %{"leader" => "Alex Chen", "injured" => "1", "err" => "No"}

      conn = post(conn, path, %{"answers" => answers})
      assert ["inline" <> _] = get_resp_header(conn, "content-disposition")
      assert "%PDF" <> _ = conn.resp_body

      refute Repo.exists?(PublishedPDF)
      assert FormAnswer.for_activity(hiker)["leader"] == "Alex Chen"
    end

    test "make nothing when an answer doesn't read", %{cast: cast, hiker: hiker, form: form} do
      conn = log_in_user(build_conn(), cast.alex)
      path = form_path(hiker, form)

      conn = post(conn, path <> "/pdf", %{"answers" => %{"injured" => "a few"}})
      assert redirected_to(conn) == path

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Injured: Enter a number, such as 3."

      refute PublishedPDF |> where(activity_id: ^hiker.id) |> Repo.exists?()
    end

    test "only for team admins", %{cast: cast, hiker: hiker, form: form} do
      conn = log_in_user(build_conn(), cast.cameron)

      assert_raise Web.Status.NotFound, fn ->
        post(conn, form_path(hiker, form) <> "/pdf", %{})
      end
    end
  end

  describe "Publish (#970)" do
    setup %{form: form} do
      %{form: form |> Ecto.Changeset.change(state: :on) |> Repo.update!()}
    end

    # A preview prints with Typst, which takes longer than render_async's 100ms.
    @print_wait 5_000

    defp publish(lv) do
      lv |> element("#org-form-publish") |> render_click()
      confirm(lv)
    end

    # The preview's Publish, once its pages have printed.
    defp confirm(lv) do
      render_async(lv, @print_wait)
      lv |> element("#publish-confirm") |> render_click()
      PublishedPDF |> order_by(desc: :id) |> limit(1) |> Repo.one!()
    end

    test "keeps the PDF with an ID, its answers, and what its verify page shows", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      conn = log_in_user(build_conn(), cast.alex)
      {:ok, lv, _html} = live(conn, form_path(hiker, form))

      refute has_element?(lv, "#org-form-in-development")
      refute has_element?(lv, "#org-form-published")

      lv
      |> form("#org-form-answers", answers: %{"leader" => "Alex Chen", "injured" => "2"})
      |> render_change()

      pdf = publish(lv)

      assert {pdf.name, pdf.subject, pdf.user_id} ==
               {"Task report", "activity:#{hiker.id}", cast.alex.id}

      assert PublishedPDF.parse_code(pdf.code)
      assert pdf.answers["leader"] == "Alex Chen"
      assert pdf.keep[":injured"] == 2
      assert %{"label" => "Injured", "text" => "2"} in pdf.shows
      assert "%PDF" <> _ = PublishedPDF.attachment(pdf).content

      assert has_element?(lv, "#org-form-current", PublishedPDF.format_code(pdf.code))
      # Who published it, by their member name, not their email.
      assert has_element?(lv, "#org-form-current", "by Alex Chen")
      refute has_element?(lv, "#org-form-current", "@")
      refute has_element?(lv, "#org-form-out-of-date")
      refute has_element?(lv, "#org-form-publish")

      {:ok, tab, _html} = live(conn, forms_path(hiker))
      assert has_element?(tab, "#activity-form-#{form.id}-state", "Published")
      assert has_element?(tab, "#activity-form-#{form.id}-pdf[href$='/pdfs/#{pdf.id}']")
      # Only out of date counts on the tab.
      refute has_element?(tab, "nav a[href='#{forms_path(hiker)}'] .badge")

      {:ok, history, _html} = live(conn, ~p"/teams/coastrange/activities/#{hiker.id}/history")
      assert render(history) =~ "Published Task report, #{PublishedPDF.format_code(pdf.code)}"
    end

    test "Publish shows a preview of every page and what publishing does, then keeps it",
         ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))

      lv |> element("#org-form-publish") |> render_click()
      assert_patch(lv, form_path(hiker, form) <> "/publish")
      render_async(lv, @print_wait)

      assert has_element?(lv, "#publish-page-1[src^='data:image/png;base64,']")
      assert has_element?(lv, "#publish-page-2")
      assert has_element?(lv, "#publish-verify", "Injured")
      assert has_element?(lv, "#publish-not-sent")
      assert has_element?(lv, "#publish-signature", "Left blank, to sign by hand")
      refute has_element?(lv, "#publish-replaces")
      refute Repo.exists?(PublishedPDF)

      # What it keeps is what it showed: the same ID.
      [shown] =
        Regex.run(
          ~r/\w{5}-\w{5}-\w{5}/,
          lv |> element("#publish-id") |> render()
        )

      lv |> element("#publish-confirm") |> render_click()
      assert_patch(lv, form_path(hiker, form))
      pdf = Repo.one!(PublishedPDF)
      assert PublishedPDF.format_code(pdf.code) == shown
      assert has_element?(lv, "#flash-info", "Published Task report, #{shown}.")

      # Cancel keeps nothing.
      lv |> element("#org-form-publish-again") |> render_click()
      render_async(lv, @print_wait)
      lv |> element("#publish-cancel") |> render_click()
      assert Repo.aggregate(PublishedPDF, :count) == 1
    end

    test "out of date names what changed, and Publish again replaces it", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      conn = log_in_user(build_conn(), cast.alex)
      {:ok, lv, _html} = live(conn, form_path(hiker, form))
      first = publish(lv)

      lv |> form("#org-form-answers", answers: %{"injured" => "3"}) |> render_change()
      assert has_element?(lv, "#org-form-out-of-date", "Injured: 0 → 3")

      {:ok, tab, _html} = live(conn, forms_path(hiker))
      assert has_element?(tab, "#activity-form-#{form.id}-state", "Out of date")
      assert has_element?(tab, "nav a[href='#{forms_path(hiker)}'] .badge", "1")

      lv |> element("#org-form-publish-again") |> render_click()
      render_async(lv, @print_wait)
      assert has_element?(lv, "#publish-replaces", PublishedPDF.format_code(first.code))
      second = confirm(lv)

      assert second.id != first.id
      assert first |> Repo.reload!() |> PublishedPDF.status() == :replaced
      refute has_element?(lv, "#org-form-out-of-date")
      # History has both, and page 1 of the new one folds under the box.
      assert has_element?(lv, "#org-form-history-published-#{first.id}", "Replaced")
      assert has_element?(lv, "#org-form-history-published-#{second.id}")

      assert has_element?(
               lv,
               ~s(#org-form-page-1 #org-form-preview[src="/teams/coastrange/pdfs/#{second.id}/preview.png"])
             )
    end

    test "a box that shows an error stops Publish, since it prints what's saved", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))

      lv |> form("#org-form-answers", answers: %{"injured" => "a few"}) |> render_change()
      assert has_element?(lv, "#org-form-publish[disabled]")
      assert has_element?(lv, "#org-form-fix-first")

      render_hook(lv, "publish", %{})
      assert render(lv) =~ "Fix the boxes marked first."
      refute Repo.exists?(PublishedPDF)

      lv |> form("#org-form-answers", answers: %{"injured" => "2"}) |> render_change()
      refute has_element?(lv, "#org-form-publish[disabled]")
      assert publish(lv).keep[":injured"] == 2

      lv |> form("#org-form-answers", answers: %{"injured" => "lots"}) |> render_change()
      assert has_element?(lv, "#org-form-publish-again[disabled]")
    end

    test "Withdraw ends it with no new one, and Publish comes back", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx

      {:ok, lv, _html} =
        cast.alex |> then(&log_in_user(build_conn(), &1)) |> live(form_path(hiker, form))

      pdf = publish(lv)

      lv |> element("#org-form-withdraw") |> render_click()

      pdf = Repo.reload!(pdf)
      assert PublishedPDF.status(pdf) == :withdrawn
      assert pdf.withdrawn_by_id == cast.alex.id
      assert has_element?(lv, "#org-form-history-published-#{pdf.id}", "Withdrawn")
      assert has_element?(lv, "#org-form-history-withdrawn-#{pdf.id}")
      refute has_element?(lv, "#org-form-published")
      assert has_element?(lv, "#org-form-publish")
    end

    test "a second admin publishing at once is told to reload", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      conn = log_in_user(build_conn(), cast.alex)
      {:ok, first_page, _html} = live(conn, form_path(hiker, form))
      {:ok, second_page, _html} = live(conn, form_path(hiker, form))

      second_page |> element("#org-form-publish") |> render_click()
      render_async(second_page, @print_wait)
      publish(first_page)
      second_page |> element("#publish-confirm") |> render_click()

      assert has_element?(second_page, "#flash-error", "Someone just published this.")
      assert Repo.aggregate(PublishedPDF, :count) == 1
    end

    test "a form that's testing prints drafts only", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      form = form |> Ecto.Changeset.change(state: :testing) |> Repo.update!()
      {:ok, lv, _html} = build_conn() |> log_in_user(cast.alex) |> live(form_path(hiker, form))

      assert has_element?(lv, "#org-form-in-development", "Testing only")
      refute has_element?(lv, "#org-form-publish")

      team = Repo.reload!(cast.team)

      assert PublishDocument.call(team, form, hiker, cast.alex, nil, DateTime.utc_now()) ==
               {:error, "This form is testing. Download a draft PDF instead."}
    end

    # A form that waits for its activity: what it needs blocks Publish, never a draft (#995).
    test "needs task.finished and task.published refuse Publish until both hold", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx

      text =
        @text
        |> String.replace("`Agency File #`\n", "`Agency File #`, finished, published\n")
        |> String.replace("\nverify shows", "needs task.finished, task.published\n\nverify shows")

      form = form |> Ecto.Changeset.change(text: text) |> Repo.update!()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      hiker =
        hiker
        |> Ecto.Changeset.change(finished_at: DateTime.add(now, 2, :hour), is_published: false)
        |> Repo.update!()

      conn = log_in_user(build_conn(), cast.alex)
      {:ok, lv, _html} = live(conn, form_path(hiker, form))
      refusal = "This form cannot be published until the activity finishes and is published."

      assert has_element?(
               lv,
               "#org-form-needed",
               "This form needs 2 things before it can be published:"
             )

      assert has_element?(lv, "#org-form-needed li", "Has finished: the activity finishes")

      assert has_element?(
               lv,
               ~s(#org-form-needed li a[href="/teams/coastrange/activities/#{hiker.id}"]),
               "the activity"
             )

      # The button stays on, and says the same as an error.
      lv |> element("#org-form-publish") |> render_click()
      assert has_element?(lv, "#flash-error", refusal)

      team = Repo.reload!(cast.team)
      assert PublishDocument.call(team, form, hiker, cast.alex, nil, now) == {:error, refusal}

      # A draft prints either way.
      conn = post(conn, form_path(hiker, form) <> "/pdf", %{"answers" => %{}})
      assert "%PDF" <> _ = conn.resp_body

      hiker =
        hiker
        |> Ecto.Changeset.change(finished_at: DateTime.add(now, -1, :hour))
        |> Repo.update!()

      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      assert has_element?(lv, "#org-form-needed", "until the activity is published.")
      assert has_element?(lv, "#org-form-needed-fix", "the activity")

      hiker |> Ecto.Changeset.change(is_published: true) |> Repo.update!()
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      refute has_element?(lv, "#org-form-needed")
      assert %PublishedPDF{name: "Task report"} = publish(lv)
    end

    test "downloads for the team's admins, and search finds it by its ID", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      conn = log_in_user(build_conn(), cast.alex)
      {:ok, lv, _html} = live(conn, form_path(hiker, form))
      pdf = publish(lv)

      assert "%PDF" <> _ = conn |> get(~p"/teams/coastrange/pdfs/#{pdf.id}") |> response(200)

      query = PublishedPDF.format_code(pdf.code)
      [group] = Search.run(cast.team, query, kinds: [:document])

      assert [%{id: id}] = group.hits
      assert id == pdf.id

      # Members never get it.
      assert_raise Web.Status.NotFound, fn ->
        build_conn() |> log_in_user(cast.cameron) |> get(~p"/teams/coastrange/pdfs/#{pdf.id}")
      end
    end
  end

  describe "signing (#993)" do
    import Swoosh.TestAssertions

    # The test form, signed by its Task leader answer, on a line under it.
    setup %{form: form} do
      text =
        @text
        |> String.replace("\nverify shows", "signed by :leader\n\nverify shows")
        |> String.replace(
          "  err         tick",
          "  signed      signature top 362pt, left 164pt, width 232pt, size 10pt\n  err         tick"
        )
        |> String.replace("  err = :err", "  signed = signer.signature\n  err = :err")

      %{form: form |> Ecto.Changeset.change(text: text, state: :on) |> Repo.update!()}
    end

    defp preview(lv, leader) do
      lv |> form("#org-form-answers", answers: %{"leader" => leader}) |> render_change()
      lv |> element("#org-form-publish") |> render_click()
      render_async(lv, 5_000)
    end

    test "the task leader signs by publishing", %{cast: cast, hiker: hiker, form: form} do
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Alex Chen")

      assert has_element?(lv, "#publish-signature", "/s/ Alex Chen")
      assert has_element?(lv, "#publish-confirm", "Sign and publish")
      refute has_element?(lv, "#publish-confirm[data-confirm]")

      lv |> element("#publish-confirm") |> render_click()
      pdf = Repo.one!(PublishedPDF)
      assert {pdf.signed_by, pdf.signed_for} == {"Alex Chen", nil}
      assert PublishedPDF.attachment(pdf).content =~ "DancingScript"
      assert has_element?(lv, "#org-form-signed", "Signed by Alex Chen")
      assert_no_email_sent()
    end

    test "another team admin signs in their own name, and the task leader gets the PDF", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      # The one member with that name, whatever its case and spaces.
      preview(lv, " cameron  RUIZ ")

      assert has_element?(
               lv,
               "#publish-signature",
               "Cameron Ruiz, the task leader, signs this form."
             )

      assert has_element?(lv, "#publish-confirm", "Sign for Cameron Ruiz")

      assert has_element?(
               lv,
               ~s(#publish-confirm[data-confirm="Sign Task report #{hiker.ref_id} yourself? It will read /s/ Alex Chen for Cameron Ruiz. Cameron Ruiz gets an email with the PDF."])
             )

      lv |> element("#publish-confirm") |> render_click()
      pdf = Repo.one!(PublishedPDF)
      assert {pdf.signed_by, pdf.signed_for} == {"Alex Chen", "Cameron Ruiz"}
      assert has_element?(lv, "#org-form-signed", "Signed by Alex Chen for Cameron Ruiz")

      assert has_element?(
               lv,
               "#org-form-history-published-#{pdf.id}",
               "Signed by Alex Chen for Cameron Ruiz"
             )

      assert_email_sent(fn email ->
        assert email.subject == "Alex Chen signed Task report #{hiker.ref_id} for you"

        assert email.text_body =~
                 "Alex Chen signed Task report #{hiker.ref_id}, Missing hiker, for you on"

        # Cameron is a member, who can't open the form's page.
        refute email.text_body =~ "Open it in SAR Duty"
        assert [%{filename: "Task_report_" <> _}] = email.attachments
      end)
    end

    test "a task leader who's a team admin also gets a link to the form's page", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      cast["Cameron Ruiz"] |> Ecto.Changeset.change(d4h_permission: 1) |> Repo.update!()
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")
      lv |> element("#publish-confirm") |> render_click()

      assert_email_sent(fn email ->
        assert email.subject == "Alex Chen signed Task report #{hiker.ref_id} for you"
        assert email.text_body =~ "Open it in SAR Duty:\n"
        assert email.text_body =~ form_path(hiker, form) <> "\n"
        assert [%{filename: "Task_report_" <> _}] = email.attachments
      end)
    end

    test "with no member by that name, it's for the name as written and nobody hears", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      lv |> form("#org-form-answers", answers: %{"leader" => "Ave Chen"}) |> render_change()

      assert has_element?(lv, "#org-form-leader", "No member is named Ave Chen")
      assert has_element?(lv, ~s(#org-form-leader-fix[href="#org-form-questions"]))

      preview(lv, "Ave Chen")

      assert has_element?(
               lv,
               ~s(#publish-confirm[data-confirm$="No member is named Ave Chen, so nobody gets an email."])
             )

      lv |> element("#publish-confirm") |> render_click()
      assert %{signed_by: "Alex Chen", signed_for: "Ave Chen"} = Repo.one!(PublishedPDF)
      assert_no_email_sent()
    end

    test "a task leader with no email won't hear about it", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      cast["Cameron Ruiz"] |> Ecto.Changeset.change(email: nil) |> Repo.update!()
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")

      assert has_element?(
               lv,
               ~s(#publish-confirm[data-confirm$="Cameron Ruiz has no email, so they won't hear about it."])
             )
    end

    test "a task leader changed since the preview refuses Publish", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")

      FormAnswer
      |> where(activity_id: ^hiker.id, name: "leader")
      |> Repo.update_all(set: [value: "Harper Nguyen"])

      lv |> element("#publish-confirm") |> render_click()

      assert has_element?(
               lv,
               "#flash-error",
               "The task leader changed. Go back and publish again."
             )

      refute Repo.exists?(PublishedPDF)
    end

    # Alex previews the form Cameron Ruiz leads and asks them to sign (#993).
    defp ask(%{cast: cast, hiker: hiker, form: form}) do
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")
      lv |> element("#publish-ask") |> render_click()
      assert_patch(lv, form_path(hiker, form))
      lv
    end

    defp sign_path(hiker, form), do: form_path(hiker, form) <> "/sign"

    test "a team admin asks the task leader, who signs from For you to do", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")

      assert has_element?(lv, "#publish-ask", "Ask Cameron Ruiz to sign")
      assert has_element?(lv, "#publish-confirm", "Sign for Cameron Ruiz")

      lv |> element("#publish-ask") |> render_click()
      assert_patch(lv, form_path(hiker, form))
      assert has_element?(lv, "#flash-info", "Asked Cameron Ruiz to sign.")
      assert has_element?(lv, "#org-form-waiting", "Waiting for Cameron Ruiz to sign")
      assert has_element?(lv, "#org-form-waiting", "by Alex Chen")
      request = Repo.one!(SignRequest)

      {:ok, tab, _html} = live(log_in_user(build_conn(), cast.alex), forms_path(hiker))

      assert has_element?(
               tab,
               "#activity-form-#{form.id}-state",
               "Waiting for Cameron Ruiz to sign"
             )

      title = "Task report #{hiker.ref_id}"

      assert_email_sent(fn email ->
        assert email.subject == "Sign #{title}"
        assert email.to == [{"Cameron Ruiz", "cameron.ruiz@example.com"}]
        assert email.text_body =~ "Alex Chen asked you to sign #{title} for Missing hiker."
        assert email.text_body =~ sign_path(hiker, form)
      end)

      cameron = log_in_user(build_conn(), cast.cameron)
      {:ok, home, _html} = live(cameron, ~p"/teams/coastrange")
      assert has_element?(home, "#to-do-sign-#{request.id}", "Sign #{title}")
      assert has_element?(home, "#to-do-sign-#{request.id}", "Missing hiker · Alex Chen asked")

      {:ok, sign, _html} = live(cameron, sign_path(hiker, form))
      render_async(sign, 5_000)
      assert has_element?(sign, "#sign-signature", "/s/ Cameron Ruiz")
      assert has_element?(sign, "#sign-page-1")

      sign |> element("#sign-confirm") |> render_click()
      pdf = Repo.one!(PublishedPDF)

      assert {pdf.signed_by, pdf.signed_for, pdf.user_id} ==
               {"Cameron Ruiz", nil, cast.cameron.id}

      assert %{ended_why: :signed} = Repo.reload!(request)
      assert has_element?(sign, "#sign-ended", "You signed it")

      assert_email_sent(fn email ->
        assert email.subject == "Cameron Ruiz signed #{title}"
        assert email.to == [{"", "alex.chen@example.com"}]
        assert email.text_body =~ "Cameron Ruiz signed #{title}, Missing hiker, on"
        assert email.text_body =~ "Open it in SAR Duty:\n"
        assert email.text_body =~ form_path(hiker, form) <> "\n"
        assert [%{filename: "Task_report_" <> _}] = email.attachments
      end)

      {:ok, home, _html} = live(cameron, ~p"/teams/coastrange")
      refute has_element?(home, "#to-do-sign-#{request.id}")
    end

    test "only the member asked opens the sign page", ctx do
      ask(ctx)

      assert_raise Web.Status.NotFound, fn ->
        live(log_in_user(build_conn(), ctx.cast.alex), sign_path(ctx.hiker, ctx.form))
      end
    end

    test "Cancel request ends it, and its link says so", ctx do
      lv = ask(ctx)
      lv |> element("#org-form-cancel-request") |> render_click()

      refute has_element?(lv, "#org-form-waiting")
      assert has_element?(lv, "#flash-info", "Cancelled the request to Cameron Ruiz.")
      assert %{ended_why: :cancelled} = Repo.one!(SignRequest)

      cameron = log_in_user(build_conn(), ctx.cast.cameron)
      {:ok, sign, _html} = live(cameron, sign_path(ctx.hiker, ctx.form))
      assert has_element?(sign, "#sign-ended", "This request has ended.")
      refute has_element?(sign, "#sign-confirm")
    end

    test "a team admin who signs for them ends the request", ctx do
      lv = ask(ctx)
      lv |> element("#org-form-publish") |> render_click()
      render_async(lv, 5_000)
      lv |> element("#publish-confirm") |> render_click()

      assert %{signed_for: "Cameron Ruiz"} = Repo.one!(PublishedPDF)
      assert %{ended_why: :signed_for} = Repo.one!(SignRequest)
      refute has_element?(lv, "#org-form-waiting")
    end

    test "a new task leader ends the request", ctx do
      lv = ask(ctx)
      lv |> form("#org-form-answers", answers: %{"leader" => "Harper Nguyen"}) |> render_change()

      refute has_element?(lv, "#org-form-waiting")
      assert %{ended_why: :leader_changed} = Repo.one!(SignRequest)
    end

    test "the Forms tab stops waiting once the Task Leader's Name names someone else", ctx do
      ask(ctx)

      FormAnswer
      |> where(activity_id: ^ctx.hiker.id, name: "leader")
      |> Repo.update_all(set: [value: "Harper Nguyen"])

      {:ok, tab, _html} = live(log_in_user(build_conn(), ctx.cast.alex), forms_path(ctx.hiker))
      assert has_element?(tab, "#activity-form-#{ctx.form.id}-state", "Not published")
    end

    test "asking again replaces the request and emails again", ctx do
      ask(ctx)
      ask(ctx)

      assert [%{ended_why: :replaced}, %{ended_why: nil}] =
               SignRequest |> order_by(:id) |> Repo.all()
    end

    test "a task leader with no email can't be asked", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      cast["Cameron Ruiz"] |> Ecto.Changeset.change(email: nil) |> Repo.update!()
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")

      refute has_element?(lv, "#publish-ask")

      assert has_element?(
               lv,
               "#publish-cant-ask",
               "Cameron Ruiz has no email, so they cannot log in to sign it."
             )
    end

    test "a task leader with No access can't be asked", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      cast["Cameron Ruiz"] |> Ecto.Changeset.change(d4h_permission: 4) |> Repo.update!()
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")

      refute has_element?(lv, "#publish-ask")

      assert has_element?(
               lv,
               "#publish-cant-ask",
               "Cameron Ruiz has No access in D4H, so they cannot log in to sign it."
             )
    end

    test "with member logins off, only a task leader who's a team admin can be asked", ctx do
      %{cast: cast, hiker: hiker, form: form} = ctx
      cast.team |> Ecto.Changeset.change(member_logins: false) |> Repo.update!()
      {:ok, lv, _html} = live(log_in_user(build_conn(), cast.alex), form_path(hiker, form))
      preview(lv, "Cameron Ruiz")

      assert has_element?(
               lv,
               "#publish-cant-ask",
               "Member logins are off, so Cameron Ruiz cannot log in to sign it."
             )
    end
  end
end

unless Code.ensure_loaded?(Credo.Check.WebRepoGet),
  do: Code.require_file("credo/check/web_repo_get.ex")

defmodule Credo.Check.WebRepoGetTest do
  use Credo.Test.Case

  alias Credo.Check.WebRepoGet

  setup_all do
    {:ok, _apps} = Application.ensure_all_started(:credo)
    :ok
  end

  test "#32's shape: a record loaded by an id from the URL" do
    """
    defmodule Web.MemberLive do
      alias App.Repo

      def mount(%{"id" => id}, _session, socket),
        do: {:ok, assign(socket, member: Repo.get!(Member, id))}
    end
    """
    |> to_source_file("lib/web/live/member_live.ex")
    |> run_check(WebRepoGet)
    |> assert_issue(fn issue -> assert issue.trigger == "get!" end)
  end

  test "Repo.get at the end of a pipe, by its full name" do
    """
    defmodule Web.ActivityController do
      def show(conn, %{"id" => id}), do: Activity |> App.Repo.get(id) |> render(conn)
    end
    """
    |> to_source_file("lib/web/controllers/activity_controller.ex")
    |> run_check(WebRepoGet)
    |> assert_issue(fn issue -> assert issue.trigger == "get" end)
  end

  test "a captured Repo.get" do
    """
    defmodule Web.MembersLive do
      alias App.Repo

      def members(ids), do: Enum.map(ids, &Repo.get(Member, &1))
    end
    """
    |> to_source_file("lib/web/live/members_live.ex")
    |> run_check(WebRepoGet)
    |> assert_issue()
  end

  test "a lookup through the team passes" do
    """
    defmodule Web.MemberLive do
      def mount(%{"id" => id}, _session, socket),
        do: {:ok, assign(socket, member: Member.find!(socket.assigns.current_team, id))}
    end
    """
    |> to_source_file("lib/web/live/member_live.ex")
    |> run_check(WebRepoGet)
    |> refute_issues()
  end

  test "other Repo calls and other modules' get pass" do
    """
    defmodule Web.MemberLive do
      alias App.Repo

      def load(team, params) do
        member = Repo.get_by!(Member, id: params["id"], team_id: team.id)
        {Repo.preload(member, :team), Map.get(params, "tab")}
      end
    end
    """
    |> to_source_file("lib/web/live/member_live.ex")
    |> run_check(WebRepoGet)
    |> refute_issues()
  end

  test "workers and operations load by ids they were handed" do
    """
    defmodule App.Worker.SendLetter do
      def perform(%{args: %{"member_id" => id}}), do: App.Repo.get!(Member, id)
    end
    """
    |> to_source_file("lib/app/worker/send_letter.ex")
    |> run_check(WebRepoGet)
    |> refute_issues()
  end
end

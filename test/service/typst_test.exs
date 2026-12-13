defmodule Service.TypstTest do
  use ExUnit.Case, async: true

  # cspell:ignore Łukasz Nowak -- a name past WinAnsi (#917)

  test "the version is pinned the same in .mise.toml, the Dockerfile, and Service.Typst" do
    version = Service.Typst.version()
    assert File.read!(".mise.toml") =~ ~s(typst = "#{version}")
    assert File.read!("Dockerfile") =~ "ARG TYPST_VERSION=#{version}"
    assert Service.Typst.installed_version() == {:ok, version}
  end

  # The release is built from the Dockerfile's images, and dev, test, and CI run what
  # .mise.toml pins, so a change to one and not the other ships a build nobody ran.
  test "Elixir and OTP are pinned the same in .mise.toml and the Dockerfile" do
    mise = File.read!(".mise.toml")
    dockerfile = File.read!("Dockerfile")

    [_, elixir, elixir_otp] = Regex.run(~r/^elixir = "([\d.]+)-otp-(\d+)"$/m, mise)
    [_, erlang] = Regex.run(~r/^erlang = "([\d.]+)"$/m, mise)

    assert docker_arg(dockerfile, "ELIXIR_VERSION") == elixir
    assert docker_arg(dockerfile, "OTP_VERSION") == erlang
    assert String.starts_with?(erlang, elixir_otp <> ".")
  end

  defp docker_arg(dockerfile, name) do
    [_, value] = Regex.run(~r/^ARG #{name}=(\S+)$/m, dockerfile)
    value
  end

  test "makes a PDF with Arimo and the images it's given" do
    png = File.read!("priv/pdf/sample-mark.png")

    assert {:ok, "%PDF-" <> _ = pdf} =
             Service.Typst.compile(
               ~s|#set text(font: "Arimo")\nŁukasz Nowak #image("mark.png")|,
               %{"mark.png" => png}
             )

    assert pdf =~ "+Arimo-Regular"
  end

  test "a warning fails the run, as an unknown font does" do
    assert {:error, warning} = Service.Typst.compile(~s|#set text(font: "Helvetica")\nHi|)
    assert warning =~ "unknown font family: helvetica"
  end

  test "an error says what Typst said" do
    assert {:error, "Typst stopped with status 1: " <> error} =
             Service.Typst.compile(~s|#image("missing.png")|)

    assert error =~ "missing.png"
  end
end

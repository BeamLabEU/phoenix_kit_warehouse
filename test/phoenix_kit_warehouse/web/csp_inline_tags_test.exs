defmodule PhoenixKitWarehouse.Web.CSPInlineTagsTest do
  @moduledoc """
  What a host's nonce-based Content-Security-Policy blocks stays out of this
  package: it renders no inline `<script>` or `<style>` (one would need the
  host's nonce) and no inline event handler, which no nonce can cover.
  Modelled on core's `PhoenixKitWeb.CSPInlineTagsTest`.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias PhoenixKitWarehouse.Web.InventoryFormLive

  @root Path.expand("../../..", __DIR__)
  @doc_heredoc ~r/@(?:moduledoc|doc|typedoc)\s+(?:~[sS])?"""\n.*?\n\s*"""/s

  # Files that may carry an inline tag without a nonce, each with its reason.
  # None today: the package renders no inline tag at all.
  @exempt []

  # The prebuilt JS `js_sources/0` declares, scanned for markup it builds.
  @bundles ["priv/static/assets/phoenix_kit_warehouse.js"]

  @tag_opening ~r/<(script|style)\b[^>]*>/s

  @events ~w(click dblclick change input submit reset invalid select focus blur focusin focusout
             keydown keyup keypress load error scroll wheel resize toggle contextmenu copy cut
             paste drop) ++
            ~w(mousedown mouseup mouseover mouseout mousemove mouseenter mouseleave) ++
            ~w(touchstart touchend touchmove pointerdown pointerup pointermove) ++
            ~w(dragstart dragend dragover dragenter dragleave animationend transitionend)
  @handler Regex.compile!("\\son[a-z]+=[\"'{]|\\son(?:#{Enum.join(@events, "|")})\\s*=\\s*[\"'{]")
  @js_url ~r/\b(?:href|src|action|formaction)\s*=\s*["'{]\s*["']?\s*javascript:/i

  test "no inline <script> or <style> in lib/ is written without a nonce" do
    offenders =
      for path <- sources(),
          path not in @exempt,
          {opening, number} <- tag_openings(path),
          not String.contains?(opening, "src="),
          not (opening =~ "CSP.nonce("),
          do: "#{path}:#{number}"

    assert offenders == [],
           "inline tags without a nonce (add a helper that feature-detects core's " <>
             "`PhoenixKitWeb.CSP.nonce/1`, as phoenix_kit_billing does):\n" <>
             Enum.join(offenders, "\n")
  end

  test "no markup in lib/ carries an inline event handler" do
    offenders =
      for path <- sources(),
          {line, number} <- path |> read() |> code_lines(),
          not (line =~ ~r/^\s*(#|iex>|\.\.\.>)/),
          line =~ @handler or line =~ @js_url,
          do: "#{path}:#{number}"

    assert offenders == [],
           "inline handlers (no nonce covers them; use a `phx-` binding or a " <>
             "`Phoenix.LiveView.JS` command):\n" <> Enum.join(offenders, "\n")
  end

  test "the patterns match what they are for" do
    assert ~S|<form phx-change="x" onsubmit="return false">| =~ @handler
    assert ~S|<button onclick={"copy()"}>| =~ @handler
    assert ~S|<form onsubmit = 'return false'>| =~ @handler
    assert ~S|<a href="javascript:void(0)">| =~ @js_url
    refute ~S|<form phx-change="x" phx-submit={%Phoenix.LiveView.JS{}}>| =~ @handler
    refute ~S|only = "x"| =~ @handler

    assert Regex.match?(@tag_opening, "<style>") and
             Regex.match?(@tag_opening, "<script\n  defer>")
  end

  # The responsibility select saves on change and is never submitted. It used
  # to say so with `onsubmit="return false"`; an empty JS command makes
  # LiveView cancel the submit and send nothing.
  test "the responsibility form cancels a submit with an empty phx-submit command" do
    html =
      render_component(&InventoryFormLive.responsibility_field/1,
        label: "Responsible",
        field_name: "performed_by_uuid",
        selected_uuid: nil,
        admin?: true,
        selectable_users: []
      )

    assert html =~ ~S|phx-change="set_responsibility"|
    assert html =~ ~S|phx-submit="[]"|
    refute html =~ "onsubmit"
  end

  test "the bundle builds no markup with an inline event handler" do
    offenders =
      for {path, line, number} <- bundle_lines(),
          line =~ ~r/\son[a-z]+=\\?["']/ or line =~ ~r/javascript:/i,
          do: "#{path}:#{number}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  # A `<style>` / `<script>` the bundle creates is checked against the page's policy like any
  # other: it is stamped with the page's nonce (core's `PhoenixKitInternals.adoptStyle`, when
  # there) before it is inserted, and never written as a string for `innerHTML`. No `eval`
  # either: `script-src` without 'unsafe-eval' blocks it.
  test "the bundle creates no unstamped <style>/<script>, and evaluates no strings" do
    lines = bundle_lines()

    offenders =
      for {{path, line, number}, index} <- Enum.with_index(lines),
          next = lines |> Enum.slice(index + 1, 6) |> Enum.map(&elem(&1, 1)),
          problem = bundle_problem(line, next),
          do: "#{path}:#{number} #{problem}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  test "the scanned bundle is the only JavaScript the module ships" do
    shipped =
      @root
      |> Path.join("{lib,priv}/**/*.{js,ts}")
      |> Path.wildcard()
      |> Enum.map(&Path.relative_to(&1, @root))

    assert Enum.sort(shipped) == Enum.sort(@bundles)
  end

  defp bundle_problem(line, next_lines) do
    cond do
      line =~ ~r/createElement\(["'](?:style|script)["']\)/ and
          not Enum.any?(next_lines, &(&1 =~ "adoptStyle")) ->
        "creates a <style>/<script> that is not stamped in the next lines"

      line =~ ~r/["'`]<(?:style|script)\b/ ->
        "builds a <style>/<script> tag as a string"

      line =~ ~r/\beval\(|new Function\(/ ->
        "evaluates a string"

      true ->
        nil
    end
  end

  # The bundles' lines without their comment lines.
  defp bundle_lines do
    for path <- @bundles,
        {line, number} <- path |> read() |> String.split("\n") |> Enum.with_index(1),
        not (line =~ ~r{^\s*(//|\*|/\*)}),
        do: {path, line, number}
  end

  defp sources do
    @root
    |> Path.join("lib/**/*.{ex,heex}")
    |> Path.wildcard()
    |> Enum.map(&Path.relative_to(&1, @root))
  end

  defp read(path), do: @root |> Path.join(path) |> File.read!()

  # Every opening `<script …>` / `<style …>` of the file with the line it starts on.
  defp tag_openings(path) do
    source = path |> read() |> markup_source()

    for [{start, length}] <- Regex.scan(@tag_opening, source, return: :index, capture: :first) do
      line = source |> binary_part(0, start) |> String.split("\n") |> length()
      {binary_part(source, start, length), line}
    end
  end

  # The source with what is not markup blanked, line numbers kept: documentation, HEEx
  # comments and Elixir comment lines (a tag there is prose).
  defp markup_source(source) do
    blank = fn text -> String.replace(text, ~r/[^\n]/, "") end

    source
    |> then(&Regex.replace(@doc_heredoc, &1, blank))
    |> then(&Regex.replace(~r/<%!--.*?--%>/s, &1, blank))
    |> then(&Regex.replace(~r/^[ \t]*#[^\n]*$/m, &1, ""))
  end

  defp code_lines(source) do
    @doc_heredoc
    |> Regex.replace(source, fn doc -> String.replace(doc, ~r/[^\n]/, "") end)
    |> String.split("\n")
    |> Enum.with_index(1)
  end
end

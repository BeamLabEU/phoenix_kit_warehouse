defmodule PhoenixKitWarehouse.Test.FormRecovery do
  @moduledoc """
  What the LiveView client does after a reconnect, which `LiveViewTest` does
  not replay (1.2, `view.ts`: `getFormsForRecovery` and `pushFormRecovery`).

  Of the forms of the page as it stood, those with an `id` and a `phx-change`
  that are not `phx-auto-recover="ignore"` are sent again, each only if the
  freshly mounted page has the same id with the same `phx-change`. The fields
  are the old ones; the event is the new form's `phx-auto-recover`, or else its
  `phx-change`.
  """

  import Phoenix.LiveViewTest

  @doc """
  Replays the forms of `old_html` on the freshly mounted `view`. `edit` changes
  the old fields, for what a browser does to them without telling the server.
  """
  def reconnect(old_html, view, edit \\ & &1) do
    old = old_html |> forms() |> Map.new(&{&1.id, &1})

    view
    |> render()
    |> forms()
    |> Enum.each(fn new ->
      with %{id: id, change: change} when is_binary(id) <- new,
           %{change: ^change, recover: recover, fields: fields} when recover != "ignore" <-
             old[id] do
        render_hook(view, new.recover || change, edit.(fields))
      end
    end)

    render(view)
  end

  @doc "Puts `value` into `field` of the `nth` form whose `phx-change` is `event`, and sends it."
  def type(view, event, nth, field, value) do
    form = view |> render() |> forms() |> Enum.filter(&(&1.change == event)) |> Enum.at(nth)
    form || raise "no form with phx-change=#{inspect(event)} number #{nth} on the page"
    render_hook(view, event, Map.put(form.fields, field, value))
  end

  @doc "The `phx-value-*` params of the `nth` button that pushes `event`."
  def click_params(view, event, nth) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([phx-click="#{event}"]))
    |> Enum.at(nth)
    |> LazyHTML.attributes()
    |> hd()
    |> Enum.flat_map(fn
      {"phx-value-" <> key, value} -> [{key, value}]
      _ -> []
    end)
    |> Map.new()
  end

  @doc "The DOM id of the `nth` input named `field`."
  def input_id(html, field, nth \\ 0) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(~s(input[name="#{field}"]))
    |> LazyHTML.attribute("id")
    |> Enum.at(nth)
  end

  defp forms(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("form[phx-change]")
    |> Enum.map(fn form ->
      %{
        id: attr(form, "id"),
        change: attr(form, "phx-change"),
        recover: attr(form, "phx-auto-recover"),
        fields: fields(form)
      }
    end)
  end

  defp fields(form) do
    form
    |> LazyHTML.query("input[name]")
    |> Enum.map(&{attr(&1, "name"), attr(&1, "value") || ""})
    |> Map.new()
  end

  defp attr(node, name), do: node |> LazyHTML.attribute(name) |> List.first()
end

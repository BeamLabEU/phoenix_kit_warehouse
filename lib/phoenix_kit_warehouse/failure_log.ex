defmodule PhoenixKitWarehouse.FailureLog do
  @moduledoc false
  # What a log line may say about a failure: its kind and where it happened,
  # never the values, which may quote the document.

  # The kind of a failure without its values: an exception's module, an
  # exit's shape (`{:timeout, ...}`), never the terms inside.
  def kind(%{__exception__: true} = exception), do: inspect(exception.__struct__)
  def kind(reason) when is_atom(reason), do: inspect(reason)
  def kind({%{__exception__: true} = exception, _stacktrace}), do: kind(exception)

  def kind(reason) when is_tuple(reason) and is_atom(elem(reason, 0)),
    do: "{#{inspect(elem(reason, 0))}, ...}"

  def kind(_reason), do: "an exit of another shape"

  # The frames of a stacktrace as module, function, arity and line - a frame
  # that carries the call's arguments is cut down to their count.
  def where(stacktrace, frames \\ 3) do
    stacktrace
    |> Enum.take(frames)
    |> Enum.map_join(" < ", fn
      {module, fun, args, location} when is_list(args) ->
        Exception.format_stacktrace_entry({module, fun, length(args), location})

      {fun, args, location} when is_function(fun) and is_list(args) ->
        Exception.format_stacktrace_entry({fun, length(args), location})

      entry ->
        Exception.format_stacktrace_entry(entry)
    end)
  end
end

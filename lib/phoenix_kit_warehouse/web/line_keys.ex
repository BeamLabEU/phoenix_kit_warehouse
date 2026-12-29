defmodule PhoenixKitWarehouse.Web.LineKeys do
  @moduledoc """
  How a document page names one of its lines in a form or an event: by what the
  line is (its item and options), never by its position.

  After a reconnect LiveView sends the open page's forms again, while the page
  reloads the stored lines, which need not stand where they stood: a line
  removed and not saved is back, or another tab has saved. `recover/5` decides
  what of such a form goes into the edit buffer.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWarehouse.Gettext

  import Phoenix.LiveView, only: [put_flash: 3]
  import PhoenixKitWeb.Components.Core.FormFieldError, only: [error: 1]

  alias PhoenixKitWarehouse.LineOptions
  alias PhoenixKitWarehouse.StockLedger
  alias PhoenixKitWarehouse.Web.Refocus
  alias PhoenixKitWarehouse.Web.TypedNumber

  @doc """
  `[{line, key}]` in the lines' order.

  Lines of one item and options get "-1of2", "-2of2" after their key: when one
  of them goes, the others' keys change too, so a key from before matches
  nothing rather than a neighbour.
  """
  @spec keyed([map()]) :: [{map(), String.t()}]
  def keyed(lines) do
    total = Enum.frequencies_by(lines, &base/1)

    lines
    |> Enum.map_reduce(%{}, fn line, seen ->
      base = base(line)
      nth = Map.get(seen, base, 0) + 1
      key = if total[base] == 1, do: base, else: "#{base}-#{nth}of#{total[base]}"
      {{line, key}, Map.put(seen, base, nth)}
    end)
    |> elem(0)
  end

  @doc "`lines` with `fun` applied to the line `key` names; as they are when it names none."
  @spec update_line([map()], String.t() | nil, (map() -> map())) :: [map()]
  def update_line(lines, key, fun) do
    Enum.map(keyed(lines), fn
      {line, ^key} -> fun.(line)
      {line, _other} -> line
    end)
  end

  @doc "`lines` without the line `key` names."
  @spec delete_line([map()], String.t() | nil) :: [map()]
  def delete_line(lines, key), do: for({line, k} <- keyed(lines), k != key, do: line)

  @doc ~S"""
  `%{key => quantity}` of the stored document's lines, for each form's "saved"
  field. `nil`, a page with no document, has none.
  """
  @spec quantities(map() | nil, String.t()) :: %{String.t() => String.t()}
  def quantities(nil, _field), do: %{}

  def quantities(%{lines: lines}, field) do
    Map.new(keyed(lines), fn {line, key} -> {key, StockLedger.format_quantity(line[field])} end)
  end

  @doc """
  The quantities the edit buffer was read from, or has just written: what the
  forms carry as "saved". Call it with that document every time the buffer is
  taken from one or written to one, and at no other time: a document read again
  without the buffer (a tab switch, a save of another field) holds numbers the
  page does not show, and the next reconnect would take the shown ones for
  typed.

  Writing or reading the buffer also ends the warnings at its lines.
  """
  def assign_saved(socket, doc, field) do
    assign(socket, saved_qty: quantities(doc, field), qty_notes: %{})
  end

  @doc """
  A quantity event: `params` name the line and carry what its field holds under
  `field`. An empty field is zero. A text that is no quantity leaves the line as
  it is, is said to be refused, and the field is drawn anew with the number the
  line has, to be focused. `prefix` is the one the page gives `input_id/3`;
  `store` turns the number into what the document's lines keep.
  """
  def set_quantity(socket, params, field, prefix, store \\ & &1) do
    key = params["line"]

    case TypedNumber.parse(params[field]) do
      :empty -> put_number(socket, key, field, store.(Decimal.new(0)))
      {:ok, number} -> put_number(socket, key, field, store.(number))
      reason -> refuse(socket, key, prefix, reason)
    end
  end

  # The hold at a line ends with another number only: a field drawn anew sends
  # the number the line has, without the person having typed anything.
  defp put_number(socket, key, field, number) do
    lines = update_line(socket.assigns.lines, key, &Map.put(&1, field, number))

    same? =
      same_number?(number_at(socket.assigns.lines, key, field), number_at(lines, key, field))

    socket = if same?, do: socket, else: TypedNumber.release(socket, {key, :quantity})
    put_quantity(socket, lines, key, field)
  end

  defp refuse(socket, key, prefix, reason) do
    case line_at(socket, key) do
      nil ->
        socket

      line ->
        message = TypedNumber.refused_message(reason, item_name(socket, line))

        socket =
          socket |> redraw(key, Refocus.refused()) |> hold_line(key) |> TypedNumber.say(message)

        Refocus.push(socket, input_id(prefix, key, socket.assigns.qty_redraw))
    end
  end

  # Holds the posting button for the line `key` names, if the page has it.
  defp hold_line(socket, key) do
    case line_at(socket, key) do
      nil -> socket
      line -> TypedNumber.hold(socket, {key, :quantity}, item_name(socket, line))
    end
  end

  defp line_at(socket, key) do
    Enum.find_value(keyed(socket.assigns.lines), fn {line, k} -> k == key && line end)
  end

  defp item_name(socket, line),
    do: Map.get(socket.assigns[:names] || %{}, line["item_uuid"]) || line["name"] || "—"

  @doc """
  Puts `lines` into the edit buffer after a quantity event for the line `key`.
  The warning at that line ends only when its quantity is another number now:
  leaving a field sends what was held once more, and so does drawing a focused
  field anew.
  """
  def put_quantity(socket, lines, key, field) do
    before = number_at(socket.assigns.lines, key, field)
    socket = assign(socket, :lines, lines)

    if same_number?(before, number_at(lines, key, field)),
      do: socket,
      else: clear_note(socket, key)
  end

  @doc "Ends the warning at a line."
  def clear_note(socket, key), do: update(socket, :qty_notes, &Map.delete(&1, key))

  defp number_at(lines, key, field) do
    case Enum.find(keyed(lines), fn {_line, k} -> k == key end) do
      {line, _key} -> StockLedger.to_decimal(line[field])
      nil -> nil
    end
  end

  defp same_number?(%Decimal{} = a, %Decimal{} = b), do: Decimal.equal?(a, b)
  defp same_number?(a, b), do: a == b

  @doc """
  The warning at a line, inside its quantity form. `note` is `:changed` (another
  quantity was saved elsewhere, over which the person's number now stands),
  `:emptied` (the field held no number, so nothing was restored) or `nil`.
  The hidden field carries it over the next reconnect.
  """
  attr(:id, :string, required: true)
  attr(:note, :atom, default: nil)
  attr(:stored, :string, default: nil)

  def line_note(assigns) do
    ~H"""
    <div :if={@note} id={@id} class="text-left">
      <input type="hidden" name="warned" value={@note} />
      <.error>{note_text(@note, @stored)}</.error>
    </div>
    """
  end

  defp note_text(:changed, quantity) do
    dgettext("default", "Changed elsewhere. Saved quantity: %{quantity}", quantity: quantity)
  end

  defp note_text(:emptied, quantity) do
    dgettext("default", "Your change was not restored. Saved quantity: %{quantity}",
      quantity: quantity
    )
  end

  @doc "The DOM id of a line's quantity input; it changes when the input is to be drawn anew."
  @spec input_id(String.t(), String.t(), map()) :: String.t()
  def input_id(prefix, key, redraw) do
    case redraw do
      %{^key => kept} -> "#{prefix}-#{key}-#{Refocus.number(kept)}"
      _ -> "#{prefix}-#{key}"
    end
  end

  @doc "The number of the refusal a line's input was drawn anew after, or nil."
  def refusal(redraw, key), do: Refocus.refusal(redraw[key])

  @doc """
  A quantity form sent again after a reconnect. `doc` is the stored document;
  `params` carry the line's key, what the field held under `field`, and in
  "saved" the quantity the old page's buffer was read from or had written.

  Another number than the saved one was typed by the person: `apply` puts it
  into the edit buffer, the way the form's own event does, and the line says so
  when the stored quantity is by now a third one. Anything else is left alone,
  so an old quantity does not return over a newer one; a field with no number
  where the stored one is not zero is said so at its line. So is a text that is
  no quantity, whatever is stored. Two lines of one item and options cannot be
  told apart, so nothing is restored to them, and the page says so.

  A field that may now show something other than the stored quantity gets a new
  id: LiveView does not redraw a focused field, yet updates "saved", so the next
  reconnect would take the old number for a typed one.
  """
  def recover(socket, %{lines: stored}, %{"line" => key} = params, field, apply) do
    typed = StockLedger.to_decimal_or_nil(params[field])
    saved = StockLedger.to_decimal_or_nil(params["saved"])
    typed_by_person? = typed && saved && !Decimal.equal?(typed, saved)

    cond do
      TypedNumber.refused?(params[field]) ->
        socket = redraw(socket, key)

        if stored_quantity(socket, key),
          do: {:noreply, socket |> note(key, :emptied) |> hold_line(key)},
          else: {:noreply, socket}

      typed_by_person? && !twin?(stored, key) ->
        changed? = changed_meanwhile?(stored_quantity(socket, key), saved, typed, params)
        {:noreply, socket} = apply.()
        {:noreply, if(changed?, do: note(socket, key, :changed), else: socket)}

      typed_by_person? ->
        message =
          dgettext(
            "default",
            "Quantities of lines with the same item were not restored after reconnecting. Check them."
          )

        {:noreply, socket |> put_flash(:error, message) |> redraw(key)}

      true ->
        socket = redraw_if_changed(socket, key, params[field])

        if emptied?(stored_quantity(socket, key), typed, saved, params),
          do: {:noreply, note(socket, key, :emptied)},
          else: {:noreply, socket}
    end
  end

  # A page with no document, or one opened before its lines had keys.
  def recover(socket, _doc, _params, _field, _apply), do: {:noreply, socket}

  # Read once, with the edit buffer (`assign_saved/3`): a reconnect sends every
  # line's form, and reading all the lines for each would grow with their square.
  defp stored_quantity(socket, key) do
    case Map.get(socket.assigns.saved_qty, key) do
      nil -> nil
      quantity -> StockLedger.to_decimal(quantity)
    end
  end

  # The stored number is neither the one the old page had nor the typed one.
  # A warning the old page showed stays while the two still differ.
  defp changed_meanwhile?(nil, _saved, _typed, _params), do: false

  defp changed_meanwhile?(current, saved, typed, params) do
    !Decimal.equal?(current, typed) &&
      (params["warned"] == "changed" || !Decimal.equal?(current, saved))
  end

  # No number in the field where the stored one is not zero: the person emptied
  # it, or typed 0 and the field was cleared on focus.
  defp emptied?(nil, _typed, _saved, _params), do: false

  defp emptied?(current, typed, saved, params) do
    lost_now? = is_nil(typed) && saved != nil && !Decimal.equal?(saved, 0)
    !Decimal.equal?(current, 0) && (lost_now? || params["warned"] == "emptied")
  end

  # Said at the top too: on a narrow screen the quantity column is out of sight.
  defp note(socket, key, note) do
    message =
      dgettext(
        "default",
        "Some quantities were changed elsewhere or not restored. Check the marked lines."
      )

    socket
    |> update(:qty_notes, &Map.put(&1, key, note))
    |> put_flash(:warning, message)
  end

  defp redraw_if_changed(socket, key, shown) do
    current = stored_quantity(socket, key)

    if current && Decimal.equal?(current, StockLedger.to_decimal(shown)),
      do: socket,
      else: redraw(socket, key)
  end

  defp redraw(socket, key, kept \\ System.unique_integer([:positive])),
    do: update(socket, :qty_redraw, &Map.put(&1, key, kept))

  # Whether the line `key` names shares its item and options with another one.
  defp twin?(lines, key) do
    case Enum.find(keyed(lines), fn {_line, k} -> k == key end) do
      {line, _key} -> Enum.count(lines, &(base(&1) == base(line))) > 1
      nil -> false
    end
  end

  defp base(line) do
    case LineOptions.line_key(line) do
      {item_uuid, []} -> "#{item_uuid || "line"}"
      {item_uuid, options} -> "#{item_uuid || "line"}-#{:erlang.phash2(options)}"
    end
  end
end

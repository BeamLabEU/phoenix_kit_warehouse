defmodule PhoenixKitWarehouse.LineOptionsTest do
  use ExUnit.Case, async: true

  alias PhoenixKitWarehouse.LineOptions

  @size_m %{"key" => "size", "value" => "m", "name" => "Size", "label" => "M"}
  @color_red %{"key" => "color", "value" => "red", "label" => "Punane"}

  describe "normalize/1" do
    test "keeps the caller's order, stringifies keys and trims" do
      assert {:ok, [@size_m, @color_red]} =
               LineOptions.normalize([
                 %{key: " size ", value: "m", name: "Size", label: "M"},
                 @color_red
               ])
    end

    test "nil and an empty list are no options" do
      assert LineOptions.normalize(nil) == {:ok, []}
      assert LineOptions.normalize([]) == {:ok, []}
    end

    test "drops blank display texts and unknown keys" do
      assert {:ok, [%{"key" => "size", "value" => "m"}]} =
               LineOptions.normalize([
                 %{"key" => "size", "value" => "m", "label" => " ", {:unknown, :field} => 1}
               ])
    end

    test "refuses what is not a list of key/value maps, and a key given twice" do
      for bad <- [
            "size=m",
            %{"size" => "m"},
            [%{"key" => "size"}],
            [%{"value" => "m"}],
            [%{"key" => "", "value" => "m"}],
            [%{"key" => "size", "value" => 1}],
            [@size_m, %{"key" => "size", "value" => "l"}]
          ] do
        assert LineOptions.normalize(bad) == :error, "accepted #{inspect(bad)}"
      end
    end
  end

  describe "normalize/1 limits" do
    defp options(count), do: for(n <- 1..count, do: %{"key" => "k#{n}", "value" => "v"})

    test "takes at most 20 options" do
      assert {:ok, stored} = LineOptions.normalize(options(20))
      assert length(stored) == 20
      assert LineOptions.normalize(options(21)) == :error
    end

    test "takes texts of at most 255 characters, counted after trimming" do
      long = String.duplicate("ä", 255)

      for field <- ~w(key value name label) do
        option = Map.put(%{"key" => "size", "value" => "m"}, field, " " <> long <> " ")
        assert {:ok, [%{^field => ^long}]} = LineOptions.normalize([option])

        assert LineOptions.normalize([Map.put(option, field, long <> "x")]) == :error,
               "accepted a long #{field}"
      end
    end

    test "strips NUL and control characters, keeping words apart at a line break" do
      assert {:ok, [%{"key" => "size", "value" => "m", "label" => "Extra Large"}]} =
               LineOptions.normalize([
                 %{
                   "key" => "si\u0000ze",
                   "value" => "\u0007m\u009F",
                   "label" => "Extra\nLarge\u0000"
                 }
               ])

      assert LineOptions.normalize([%{"key" => "\u0000", "value" => "m"}]) == :error
    end

    test "refuses what is not valid UTF-8" do
      assert LineOptions.normalize([%{"key" => "size", "value" => <<0xFF, 0xFE>>}]) == :error
    end

    # The identity of a line is read from what is stored: dropping or cutting
    # anything there would make two lines read as one.
    test "stored options are read whole, beyond the limits too" do
      long = String.duplicate("x", 256)
      stored = [%{"key" => "size", "value" => "a\tb", "label" => long} | options(25)]

      assert LineOptions.get(%{"options" => stored}) == stored
    end
  end

  describe "line_key/1" do
    test "is the item and the key/value pairs, whatever their order and labels" do
      a = %{"item_uuid" => "i", "options" => [@size_m, @color_red]}

      b = %{
        "item_uuid" => "i",
        "options" => [
          %{"key" => "color", "value" => "red", "label" => "Red"},
          %{"key" => "size", "value" => "m"}
        ]
      }

      assert LineOptions.line_key(a) == LineOptions.line_key(b)

      refute LineOptions.line_key(a) ==
               LineOptions.line_key(%{"item_uuid" => "i", "options" => [@size_m]})
    end

    test "a line without options, with nil and with an empty list are the same line" do
      plain = LineOptions.line_key(%{"item_uuid" => "i"})

      assert LineOptions.line_key(%{"item_uuid" => "i", "options" => nil}) == plain
      assert LineOptions.line_key(%{"item_uuid" => "i", "options" => []}) == plain
    end

    test "a stored value that is not options reads as none, without raising" do
      assert LineOptions.get(%{"options" => "junk"}) == []
      assert LineOptions.get(%{"options" => [%{"key" => "size"}, @size_m]}) == [@size_m]
    end

    # Posting keeps the first line of each line key: an unreadable entry that
    # read as nothing would make two different lines one, and lose the second.
    test "an unreadable stored entry still tells two lines apart" do
      key = fn options -> LineOptions.line_key(%{"item_uuid" => "i", "options" => options}) end

      refute key.([%{"key" => "size"}]) == key.([%{"key" => "colour"}])
      refute key.([%{"key" => "size"}]) == key.(nil)
      refute key.("junk") == key.("other junk")
      assert key.([%{"key" => "size"}, @size_m]) == key.([@size_m, %{"key" => "size"}])
    end

    test "a number stored by an import reads as its text; a caller still writes texts" do
      stored = %{"item_uuid" => "i", "options" => [%{"key" => "size", "value" => 42}]}

      assert LineOptions.get(stored) == [%{"key" => "size", "value" => "42"}]
      assert LineOptions.text(stored) == "Size: 42"

      assert LineOptions.line_key(stored) ==
               LineOptions.line_key(%{
                 "item_uuid" => "i",
                 "options" => [%{"key" => "size", "value" => "42"}]
               })

      assert LineOptions.normalize([%{"key" => "size", "value" => 42}]) == :error
    end
  end

  describe "put/2 and text/1" do
    test "carry copies the stored options as they are, so the identity carries over" do
      source = %{"item_uuid" => "i", "options" => [%{"key" => "size", "value" => %{"eu" => 42}}]}
      carried = LineOptions.carry(%{"item_uuid" => "i"}, source)

      assert carried["options"] == source["options"]
      assert LineOptions.line_key(carried) == LineOptions.line_key(source)
      assert LineOptions.carry(%{"options" => [@size_m]}, %{"options" => []}) == %{}
      assert LineOptions.carry(%{"options" => [@size_m]}, %{}) == %{}
    end

    test "put removes the key when there are no options" do
      assert LineOptions.put(%{"options" => [@size_m]}, []) == %{}
      assert LineOptions.put(%{}, [@size_m]) == %{"options" => [@size_m]}
    end

    test "text shows the name and the label, falling back to the key and the value" do
      line = %{"options" => [@size_m, %{"key" => "cup_color", "value" => "red"}]}

      assert LineOptions.text(line) == "Size: M, Cup color: red"
      assert LineOptions.text(%{}) == nil
    end
  end
end

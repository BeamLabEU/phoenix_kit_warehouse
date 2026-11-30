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
                 %{"key" => "size", "value" => "m", "label" => " ", "extra" => 1}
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
  end

  describe "put/2 and text/1" do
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

defmodule PhoenixKitWarehouse.Web.TypedNumberTest do
  use ExUnit.Case, async: true

  alias PhoenixKitWarehouse.Web.TypedNumber

  test "a number of zero or more" do
    for {text, number} <- [
          {"5", "5"},
          {"2,5", "2.5"},
          {"0", "0"},
          {" 7 ", "7"},
          {"12 500", "12500"}
        ] do
      assert {:ok, got} = TypedNumber.parse(text), inspect(text)
      assert Decimal.equal?(got, Decimal.new(number)), inspect(text)
    end
  end

  test "a million million and more is too large" do
    assert TypedNumber.parse("1000000000000") == :too_large
    assert {:ok, _} = TypedNumber.parse("999999999999")
  end

  test "nothing" do
    for text <- [nil, "", "   "], do: assert(TypedNumber.parse(text) == :empty)
  end

  test "everything else is refused" do
    for text <- ["abc", "12шт", "1e3", "~5", "-5", "5-", ["5"]] do
      assert TypedNumber.parse(text) == :refused, inspect(text)
    end
  end
end

defmodule PhoenixKitWarehouse.Web.FilesFolderErrorTest do
  @moduledoc """
  A failed "open the files folder" says something readable, logs the raw
  reason, and all six document forms answer it the same way. Needs no
  database: the forms' `handle_info/2` is called on a bare socket.
  """

  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKitWarehouse.{
    GoodsIssue,
    GoodsReceipt,
    InternalOrder,
    InventoryDocument,
    SupplierOrder,
    Transfer
  }

  alias PhoenixKitWarehouse.Web.FilesFolderError

  alias PhoenixKitWarehouse.Web.{
    GoodsIssueFormLive,
    GoodsReceiptFormLive,
    InternalOrderFormLive,
    InventoryFormLive,
    SupplierOrderFormLive,
    TransferFormLive
  }

  @uuid "0192f0c1-0000-7000-8000-000000000001"

  @forms [
    {GoodsIssueFormLive, :issue, GoodsIssue},
    {GoodsReceiptFormLive, :receipt, GoodsReceipt},
    {InternalOrderFormLive, :order, InternalOrder},
    {InventoryFormLive, :doc, InventoryDocument},
    {SupplierOrderFormLive, :order, SupplierOrder},
    {TransferFormLive, :transfer, Transfer}
  ]

  @changeset_reason %Ecto.Changeset{
    changes: %{note: "private note"},
    errors: [storage_folder_uuid: {"does not exist", []}],
    valid?: false
  }

  @reasons [
    {"folder not created", :create_folder_failed,
     "Could not create the files folder. Try again, or contact an administrator.",
     "create_folder_failed"},
    {"folder not saved on the document", @changeset_reason,
     "Could not link the files folder to this document. Try again, or contact an administrator.",
     "storage_folder_uuid"},
    {"an unknown reason", {:boom, %{path: "/srv/x"}},
     "Could not open the files folder. Try again, or contact an administrator.", "boom"},
    {"a resolution that raised", :raised,
     "Could not open the files folder. Try again, or contact an administrator.", ":raised"}
  ]

  setup do
    Gettext.put_locale(PhoenixKitWarehouse.Gettext, "en")
    :ok
  end

  for {form, assign_key, schema} <- @forms, {label, reason, message, logged} <- @reasons do
    test "#{inspect(form)}: #{label}" do
      document = struct(unquote(schema), uuid: @uuid)

      socket = %Phoenix.LiveView.Socket{
        assigns:
          Map.new([
            {:__changed__, %{}},
            {:flash, %{}},
            {:files_folder_loading, true},
            {unquote(assign_key), document}
          ])
      }

      {{:noreply, socket}, log} =
        with_log(fn ->
          unquote(form).handle_info(
            {:files_folder_result, {:error, unquote(Macro.escape(reason))}},
            socket
          )
        end)

      assert socket.assigns.flash == %{"error" => unquote(message)}
      refute socket.assigns.files_folder_loading
      assert log =~ unquote(logged)
      assert log =~ @uuid
      refute log =~ "private note"
    end
  end

  describe "resolve_async/2" do
    test "sends the form what the resolution returned" do
      FilesFolderError.resolve_async(%GoodsIssue{uuid: @uuid}, fn -> {:ok, :folder} end)

      assert_receive {:files_folder_result, {:ok, :folder}}, 5_000
    end

    for {label, kind, logged} <- [
          {"a raise", :raise, "raised ArgumentError"},
          {"a match error", :match, "raised MatchError"},
          {"an exit", :exit, "exited {:timeout, ...}"},
          {"a throw", :throw, "threw"}
        ] do
      test "answers #{label} with {:error, :raised}, logging frames and no values" do
        {_, log} =
          with_log(fn ->
            FilesFolderError.resolve_async(%GoodsIssue{uuid: @uuid}, fn ->
              {:ok, fail(unquote(kind))}
            end)

            assert_receive {:files_folder_result, {:error, :raised}}, 5_000
          end)

        assert log =~ unquote(logged)
        assert log =~ "PhoenixKitWarehouse.GoodsIssue #{@uuid}"
        assert log =~ ~r/files_folder_error_test\.exs:\d+/
        refute log =~ "private note"
      end
    end
  end

  # `String.to_integer/1` fails with the value among the arguments of the top
  # frame, which is what a log line must not repeat. The tuples keep the calls
  # out of tail position, so that the frame of this file stays on the stack.
  defp fail(:raise), do: {:ok, String.to_integer(private_note())}
  defp fail(:match), do: {:ok, :nothing = private_note()}
  defp fail(:exit), do: {:ok, exit({:timeout, private_note()})}
  defp fail(:throw), do: {:ok, throw(private_note())}

  # Not a literal, so the compiler cannot see through it.
  defp private_note, do: Enum.join(["private", "note"], " ")
end

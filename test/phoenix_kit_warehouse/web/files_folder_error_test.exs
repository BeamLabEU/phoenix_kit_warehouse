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

  describe "guard/2" do
    test "passes the result of the resolution through" do
      assert FilesFolderError.guard(%GoodsIssue{uuid: @uuid}, fn -> {:ok, :folder} end) ==
               {:ok, :folder}
    end

    for {label, fun, logged} <- [
          {"a raise", quote(do: fn -> raise "private note" end), "raised RuntimeError"},
          {"an Erlang error", quote(do: fn -> :erlang.error(:badarg) end),
           "raised ArgumentError"},
          {"an exit", quote(do: fn -> exit({:timeout, "private note"}) end), "exited"}
        ] do
      test "turns #{label} into {:error, :raised} and logs no message text" do
        {result, log} =
          with_log(fn ->
            FilesFolderError.guard(%GoodsIssue{uuid: @uuid}, unquote(fun))
          end)

        assert result == {:error, :raised}
        assert log =~ unquote(logged)
        assert log =~ "PhoenixKitWarehouse.GoodsIssue #{@uuid}"
        refute log =~ "private note"
      end
    end
  end
end

defmodule PhoenixKitWarehouse.InventoryAI.PhotoStoreTest do
  # An uploaded photo of the photo inventory goes into the document's Storage
  # folder (spec §5.3, §10.1): the folder made on first use, the file the
  # person's, visible on the Files tab, one of the photos start_run takes.
  use PhoenixKitWarehouse.DataCase, async: false

  # Storage says it cannot queue the variants: there is no Oban in the suite.
  @moduletag :capture_log

  import ExUnit.CaptureLog
  import PhoenixKitWarehouse.Test.InventoryAIFixtures

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Folder
  alias PhoenixKitWarehouse.Inventories
  alias PhoenixKitWarehouse.InventoryAI
  alias PhoenixKitWarehouse.InventoryAI.Photos
  alias PhoenixKitWarehouse.StorageFolders
  alias PhoenixKitWarehouse.Test.Repo

  @fixture Path.expand("../../fixtures/inventory_ai/shelf.heic", __DIR__)

  setup do
    local_bucket!()
    %{user: user!(), doc: draft!(Ecto.UUID.generate(), [])}
  end

  defp upload(name \\ "shelf.heic") do
    path = Path.join(System.tmp_dir!(), "pkw-upload-#{System.unique_integer([:positive])}")
    File.cp!(@fixture, path)
    on_exit(fn -> File.rm(path) end)
    %{path: path, client_name: name, client_type: "image/heic"}
  end

  test "the photo is stored in the document's folder, made on first use", ctx do
    assert ctx.doc.storage_folder_uuid == nil

    assert {:ok, file} = InventoryAI.store_photo(ctx.doc, upload(), ctx.user)

    folder = Inventories.get_document!(ctx.doc.uuid).storage_folder_uuid
    assert folder
    assert file.folder_uuid == folder
    assert file.user_uuid == ctx.user.uuid
    assert file.original_file_name == "shelf.heic"
    assert Storage.get_file(file.uuid)
  end

  test "the same photo again is the same file, still in the folder", ctx do
    {:ok, first} = InventoryAI.store_photo(ctx.doc, upload(), ctx.user)
    {:ok, again} = InventoryAI.store_photo(ctx.doc, upload("again.heic"), ctx.user)

    assert again.uuid == first.uuid
  end

  # The page words every refusal the same way, so the log is the only place
  # that keeps the reason. The file is named "private note" to show that the
  # line carries no values.
  describe "a refused photo is logged" do
    defp refused(doc, actor) do
      with_log(fn -> InventoryAI.store_photo(doc, upload("private note.heic"), actor) end)
    end

    defp assert_logged(log, doc, line) do
      assert log =~ "a photo of stocktake #{doc.uuid} could not be stored#{line}"
      refute log =~ "private note"
    end

    defp with_folder(ctx) do
      {:ok, folder} = StorageFolders.ensure_for_inventory(ctx.doc, ctx.user.uuid)
      {Inventories.get_document!(ctx.doc.uuid), folder}
    end

    test "when the folder cannot be made", ctx do
      {result, log} = refused(ctx.doc, Ecto.UUID.generate())

      assert result == {:error, :create_folder_failed}
      assert_logged(log, ctx.doc, " (folder): :create_folder_failed")
    end

    test "when no bucket is enabled", ctx do
      Repo.update_all(Storage.Bucket, set: [enabled: false])

      {result, log} = refused(ctx.doc, ctx.user)

      assert result == {:error, :no_buckets_configured}
      assert_logged(log, ctx.doc, " (file): :no_buckets_configured")
    end

    test "when no bucket takes the file", ctx do
      Repo.update_all(Storage.Bucket, set: [endpoint: "/dev/null/bucket"])
      Storage.Manager.invalidate_bucket_cache()

      {result, log} = refused(ctx.doc, ctx.user)

      assert result == {:error, "Failed to store file in any bucket"}
      assert_logged(log, ctx.doc, " (file): Failed to store file in any bucket")
    end

    test "with the errors of a refused file row, not its values", ctx do
      {doc, _folder} = with_folder(ctx)

      {result, log} = refused(doc, Ecto.UUID.generate())

      assert {:error, %Ecto.Changeset{}} = result
      assert_logged(log, doc, " (file): [user_uuid:")
    end

    test "when the document's folder is in the trash", ctx do
      {doc, folder} = with_folder(ctx)

      Repo.update_all(from(f in Folder, where: f.uuid == ^folder.uuid),
        set: [trashed_at: DateTime.utc_now() |> DateTime.truncate(:second)]
      )

      {result, log} = refused(doc, ctx.user)

      assert result == {:error, :folder_unavailable}
      assert_logged(log, doc, " (link): :folder_unavailable")
    end

    test "when storing it raises, with where it failed", ctx do
      gone = %{upload() | path: "/nonexistent/private note", client_name: "private note.heic"}

      {result, log} = with_log(fn -> InventoryAI.store_photo(ctx.doc, gone, ctx.user) end)

      assert result == {:error, :not_stored}
      assert_logged(log, ctx.doc, ": raised File.Error at ")
      assert log =~ ~r/inventory_ai\/photos\.ex:\d+/
    end

    # Core puts an inspected exception after the colon, and that may quote
    # what was being stored.
    test "a text of core's is cut before the term it quotes" do
      text = ~s|Error storing file: %RuntimeError{message: "private note"}|

      assert Photos.log_reason(text) == "Error storing file"
    end

    test "a reason of an unknown shape is named, not printed" do
      assert Photos.log_reason({:denied, "private note"}) == "a reason of another shape"
    end
  end
end

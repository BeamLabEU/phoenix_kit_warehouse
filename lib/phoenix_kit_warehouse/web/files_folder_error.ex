defmodule PhoenixKitWarehouse.Web.FilesFolderError do
  @moduledoc false
  # How the six document forms open a document's files folder
  # (`StorageFolders.ensure_for_*/2`) and what they do when it fails: stop the
  # spinner, say something readable and log the reason for the operator. The
  # call runs in a task, and a crash there must still answer the form, or it
  # would spin forever.

  use Gettext, backend: PhoenixKitWarehouse.Gettext

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias PhoenixKitWarehouse.FailureLog

  require Logger

  # Enough to get past Ecto's own frames to the line of this package.
  @frames 8

  @doc """
  Runs `resolve`, the folder resolution of `document`, in a task and sends the
  calling form `{:files_folder_result, result}`: what `resolve` returned, or
  `{:error, :raised}` when it raised, exited or threw. The log gets the kind of
  the failure and its frames, not the values: they may quote the document.
  """
  def resolve_async(document, resolve) do
    form = self()

    Task.Supervisor.start_child(PhoenixKitWarehouse.TaskSupervisor, fn ->
      send(form, {:files_folder_result, guard(document, resolve)})
    end)
  end

  defp guard(document, resolve) do
    resolve.()
  rescue
    exception ->
      crashed(document, "raised #{FailureLog.kind(exception)}", __STACKTRACE__)
  catch
    :exit, reason ->
      crashed(document, "exited #{FailureLog.kind(reason)}", __STACKTRACE__)

    :throw, _value ->
      crashed(document, "threw", __STACKTRACE__)
  end

  defp crashed(%schema{uuid: uuid}, what, stacktrace) do
    Logger.warning(
      "[PhoenixKitWarehouse] the files folder task of #{inspect(schema)} #{uuid} " <>
        "#{what} at #{FailureLog.where(stacktrace, @frames)}"
    )

    {:error, :raised}
  end

  @doc "Answers a failed folder resolution for `document` on its form."
  def put(socket, %schema{uuid: uuid}, reason) do
    Logger.warning(
      "[PhoenixKitWarehouse] could not open the files folder of " <>
        "#{inspect(schema)} #{uuid}: #{inspect(loggable(reason))}"
    )

    socket
    |> assign(:files_folder_loading, false)
    |> put_flash(:error, message(reason))
  end

  # A changeset carries the whole document; its errors say what went wrong.
  defp loggable(%Ecto.Changeset{errors: errors}), do: errors
  defp loggable(reason), do: reason

  defp message(:create_folder_failed),
    do:
      dgettext(
        "default",
        "Could not create the files folder. Try again, or contact an administrator."
      )

  defp message(%Ecto.Changeset{}),
    do:
      dgettext(
        "default",
        "Could not link the files folder to this document. Try again, or contact an administrator."
      )

  defp message(_reason),
    do:
      dgettext(
        "default",
        "Could not open the files folder. Try again, or contact an administrator."
      )
end

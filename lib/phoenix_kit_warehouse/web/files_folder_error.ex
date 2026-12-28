defmodule PhoenixKitWarehouse.Web.FilesFolderError do
  @moduledoc false
  # What the six document forms do when `StorageFolders.ensure_for_*/2`
  # fails: stop the spinner, say something readable and log the reason for the
  # operator. The call runs in a task, so `guard/2` turns a crash into an
  # answer; without one the form would spin forever.

  use Gettext, backend: PhoenixKitWarehouse.Gettext

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  require Logger

  @doc """
  Runs `resolve`, the folder resolution of `document`, and returns its answer,
  or `{:error, :raised}` when it raised or exited. Only the exception module is
  logged: its message may quote the document.
  """
  def guard(document, resolve) do
    resolve.()
  rescue
    exception -> crashed(document, "raised #{inspect(exception.__struct__)}")
  catch
    :exit, _reason -> crashed(document, "exited")
  end

  defp crashed(%schema{uuid: uuid}, what) do
    Logger.warning(
      "[PhoenixKitWarehouse] the files folder task of #{inspect(schema)} #{uuid} #{what}"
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

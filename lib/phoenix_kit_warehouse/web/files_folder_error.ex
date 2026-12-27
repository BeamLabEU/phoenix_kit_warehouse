defmodule PhoenixKitWarehouse.Web.FilesFolderError do
  @moduledoc false
  # What the six document forms do when `StorageFolders.ensure_for_*/2`
  # answers `{:error, reason}`: stop the spinner, say something readable and
  # log the reason for the operator.

  use Gettext, backend: PhoenixKitWarehouse.Gettext

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  require Logger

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

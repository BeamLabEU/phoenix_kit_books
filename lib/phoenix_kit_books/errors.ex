defmodule PhoenixKitBooks.Errors do
  @moduledoc """
  The one place an error reason becomes a sentence a person reads.

  Contexts return atoms (`{:error, :stale}`) and changesets; LiveViews call
  `message/1` where they put up a flash.

  A reason nothing here knows is logged, not shown: an inspected term in a
  flash tells the reader nothing.
  """

  use Gettext, backend: PhoenixKitBooks.Gettext

  require Logger

  alias PhoenixKitWeb.Components.Core.Input

  @doc "A translated, user-facing sentence for an error reason."
  @spec message(term()) :: String.t()
  def message(:gallery_storage), do: gettext("The book's media library could not be set up.")
  def message(:gallery_image), do: gettext("Choose an image from this book's media.")
  def message(:gallery_details), do: gettext("Check the gallery settings and image details.")

  def message(:figure_details), do: gettext("Check the figure's caption, texts and placement.")

  def message(:figure_moved),
    do: gettext("The text changed while the figure was open. Select the place and try again.")

  def message({:format_fields, _fields}), do: gettext("Check the format's settings.")
  def message(:format_exists), do: gettext("The book already has this format.")
  def message(:format_limit), do: gettext("The book has as many formats as it can take.")

  def message({:cover_fields, _fields}), do: gettext("Check the cover's settings.")

  def message(:cover_missing),
    do: gettext("The cover has no artwork yet. Choose its images on the Cover tab.")

  def message(:no_printer), do: gettext("This format names no printer to check it for.")

  def message(:not_generated), do: gettext("This format cannot be generated yet.")
  def message(:no_storage), do: gettext("The site has no storage to keep the file in.")
  def message(:edition_storage), do: gettext("The file could not be kept.")
  def message({:style_fields, _options}), do: gettext("Check the text styles.")
  def message(:layout_fields), do: gettext("Check the page template's settings.")

  def message({:typeset, detail}) do
    Logger.warning("[books] typesetting failed: #{for_log(detail)}")
    gettext("The book could not be typeset.")
  end

  def message(:gallery_changed),
    do: gettext("The gallery changed. Review the current order and try again.")

  def message(:generated_page),
    do: gettext("This page is generated from the book outline or properties.")

  def message(:unauthorized), do: gettext("You do not have permission to do that.")
  def message(:not_found), do: gettext("That no longer exists.")

  def message(:stale) do
    gettext(
      "This chapter was saved by someone else since you opened it. Reload it to see their version."
    )
  end

  def message(:draft_changed),
    do: gettext("Your draft changed in another tab. Copy any unsaved edits before reloading.")

  def message(:not_text) do
    gettext("This text contains a character a chapter cannot hold. Remove it and save again.")
  end

  def message(:too_large),
    do: gettext("This chapter is too long to save. Split it into two chapters.")

  def message(:invalid_order) do
    gettext(
      "The chapter list changed while you were reordering it. Reload the page and try again."
    )
  end

  def message(%Ecto.Changeset{} = changeset), do: changeset_message(changeset)
  def message({:error, reason}), do: message(reason)

  def message(other) do
    Logger.warning("[books] no message for error #{for_log(other)}")
    gettext("Something went wrong. Try again.")
  end

  @doc """
  An error reason fit for a log line. A changeset is reduced to its messages,
  since it may carry a chapter's whole text.
  """
  @spec for_log(term()) :: String.t()
  def for_log(%Ecto.Changeset{} = changeset), do: changeset_message(changeset)
  def for_log({:error, reason}), do: for_log(reason)
  def for_log(reason), do: inspect(reason, limit: 10, printable_limit: 200)

  @doc """
  Every error on a changeset, as one sentence, through the same translation
  core's `<.input>` uses.
  """
  @spec changeset_message(Ecto.Changeset.t()) :: String.t()
  def changeset_message(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(&Input.translate_error/1)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end
end

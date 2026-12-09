defmodule PhoenixKitBooks.Opaque do
  @moduledoc """
  An image without transparency, for a file a printer takes.

  A printer's checks refuse a page that is not flat, and an image with an
  alpha channel is not. `image/1` answers a JPEG or a PNG that has none as
  it is, and everything else as a JPEG flattened onto white, made by core's
  `ImageProcessor` (ImageMagick). Where that cannot be done the image is
  answered as it is: the file is still made, with that image as it was.
  """

  require Logger

  alias PhoenixKit.Modules.Storage.ImageProcessor

  @type image :: %{name: String.t(), data: binary()}

  @doc "The image as one without transparency: itself, or a JPEG flattened onto white."
  @spec image(image()) :: image()
  def image(%{name: name, data: data} = image) do
    if opaque?(data), do: image, else: flatten(image, Path.rootname(name))
  end

  @doc "Whether the bytes are an image that cannot hold transparency: a JPEG, or a PNG without alpha."
  @spec opaque?(binary()) :: boolean()
  def opaque?(<<0xFF, 0xD8, _::binary>>), do: true

  # Greyscale, colour or a palette, without an alpha channel: transparency
  # can then only come from a tRNS chunk, which stands before the pixels.
  def opaque?(
        <<0x89, "PNG\r\n", 0x1A, "\n", _::32, "IHDR", _::64, _depth, type, _::binary>> = png
      )
      when type in [0, 2, 3],
      do: not chunk?(binary_part(png, 8, byte_size(png) - 8), "tRNS")

  def opaque?(_data), do: false

  defp chunk?(<<_length::32, "IDAT", _::binary>>, _name), do: false
  defp chunk?(<<_length::32, name::binary-4, _::binary>>, name), do: true

  defp chunk?(<<length::32, _name::binary-4, rest::binary>>, name)
       when byte_size(rest) >= length + 4,
       do: chunk?(binary_part(rest, length + 4, byte_size(rest) - length - 4), name)

  defp chunk?(_data, _name), do: false

  defp flatten(%{name: name, data: data} = image, root) do
    dir = Path.join(System.tmp_dir!(), "books-opaque-#{Ecto.UUID.generate()}")
    input = Path.join(dir, "in" <> Path.extname(name))
    output = Path.join(dir, "out.jpg")

    try do
      File.mkdir_p!(dir)
      File.write!(input, data)

      with {:ok, _path} <- ImageProcessor.full_jpeg(input, output, quality: 95),
           {:ok, flat} <- File.read(output) do
        %{name: root <> ".jpg", data: flat}
      else
        error ->
          Logger.warning("[books] an image was not flattened: #{inspect(error)}")
          image
      end
    rescue
      error ->
        Logger.warning("[books] an image was not flattened: #{Exception.message(error)}")
        image
    after
      File.rm_rf(dir)
    end
  end
end

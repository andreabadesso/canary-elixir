defmodule Edge.Rsa do
  @moduledoc """
  The game's RSA: one block of 128 bytes without padding, whose first byte is zero.
  The key is the one of the world, so a block opened here can be sealed for it again.
  """
  require Record
  Record.defrecordp(:key, :RSAPrivateKey, Record.extract(:RSAPrivateKey, from_lib: "public_key/include/public_key.hrl"))

  @size 128

  def load(file) do
    [entry | _] = file |> File.read!() |> :public_key.pem_decode()
    key(modulus: n, publicExponent: e, privateExponent: d) = :public_key.pem_entry_decode(entry)
    :persistent_term.put(__MODULE__, {n, e, d})
  end

  @doc "What was sealed, without the leading zero; `:error` for anything else."
  def open(<<sealed::binary-size(@size)>>) do
    {n, _, d} = :persistent_term.get(__MODULE__)

    case power(sealed, d, n) do
      <<0, plain::binary>> -> {:ok, plain}
      _ -> :error
    end
  end

  def open(_), do: :error

  def seal(<<plain::binary-size(@size - 1)>>) do
    {n, e, _} = :persistent_term.get(__MODULE__)
    power(<<0, plain::binary>>, e, n)
  end

  defp power(block, exponent, modulus) do
    out = :crypto.mod_pow(block, exponent, modulus)
    :binary.copy(<<0>>, @size - byte_size(out)) <> out
  end
end

defmodule Edge.Wire do
  @moduledoc """
  Packets of game protocol 1532, as far as this service has to understand them.
  Nothing here raises on what a stranger may send: it answers `:error`.
  """
  import Bitwise

  @version 1532
  # Versions the page ever had or may get, whose requests begin alike.
  @pages 1500..1999
  @enter_account 0x01
  @enter_game 0x0A
  @error 0x0B
  @motd 0x14
  @dismissed 0x14
  @session_key 0x28
  @character_list 0x64
  @longest_login 1024
  @longest_first_packet 1024
  @longest_world_name 64

  # ---- login: what the browser asks

  @doc """
  Reads the request for the character list from the start of a stream:
  `{:ok, %{key: xtea_key, account: account, password: password}}`, `{:outdated, xtea_key}`
  for a page that was open since before an update, `:more` or `:error`.
  """
  def read_login(<<size::little-16, _::binary>>) when size < 4 or size > @longest_login, do: :error

  def read_login(<<size::little-16, packet::binary-size(size), _::binary>>) do
    with <<sum::little-32, body::binary>> <- packet,
         ^sum <- :erlang.adler32(body),
         # opcode, system, version, then 17 bytes about the client's files
         <<@enter_account, _system::16, version::little-16, _::binary-size(17), sealed::binary-size(128), _::binary>> <-
           body,
         true <- version in @pages,
         {:ok, <<key::binary-size(16), plain::binary>>} <- Edge.Rsa.open(sealed),
         {:version, @version, _} <- {:version, version, key},
         {:ok, account, plain} <- text(plain),
         {:ok, password, _} <- text(plain) do
      {:ok, %{key: key, account: account, password: password}}
    else
      {:version, _, key} -> {:outdated, key}
      _ -> :error
    end
  end

  def read_login(stream) when byte_size(stream) <= @longest_login + 2, do: :more
  def read_login(_), do: :error

  # ---- login: what the world used to answer

  def refusal(key, text), do: answer(key, <<@error, string(text)::binary>>)

  @doc "The message of the day, the session and the characters, for a server where everybody is premium."
  def characters(key, %{motd: motd, session: session, world: world, host: host, port: port, names: names}) do
    names = Enum.take(names, 255)

    answer(key, [
      if(motd, do: [@motd, string(motd)], else: []),
      [@session_key, string(session)],
      # one world, number 0, not a preview
      [@character_list, 1, 0, string(world), string(host), <<port::little-16>>, 0],
      [length(names), for(name <- names, do: [0, string(name)])],
      # account ok, premium, for ever
      [0, 1, <<0::32>>]
    ])
  end

  defp answer(key, body) do
    body = IO.iodata_to_binary(body)
    padding = 7 - rem(byte_size(body), 8)
    sealed = encrypt(key, <<padding, body::binary, 0::size(padding)-unit(8)>>)
    <<div(byte_size(sealed), 8)::little-16, :erlang.adler32(sealed)::little-32, sealed::binary>>
  end

  # ---- game: the first packet, which carries the session

  @doc """
  Reads what a client says before it is let in, the name of the world and the packet
  with its session: `{:ok, %{session: _, character: _, swap: fun, rest: _}}`, where
  `swap.(ticket)` is the same stream with another session of the same length. Of a page
  from before an update only `{:outdated, xtea_key}` is known.
  """
  def read_entrance(stream) do
    case :binary.split(stream, "\n") do
      [name, packet] when byte_size(name) <= @longest_world_name -> read_first(name <> "\n", packet)
      [name] when byte_size(name) <= @longest_world_name -> :more
      _ -> :error
    end
  end

  defp read_first(_, <<blocks::little-16, _::binary>>) when blocks == 0 or blocks * 8 > @longest_first_packet,
    do: :error

  defp read_first(prelude, <<blocks::little-16, sequence::binary-size(4), body::binary-size(blocks * 8), rest::binary>>) do
    with <<_padding, @enter_game, _system::16, version::little-16, _client::32, tail::binary>> <- body,
         true <- version in @pages,
         {:ok, _, tail} <- text(tail),
         {:ok, _, <<_preview, sealed::binary-size(128), after_seal::binary>>} <- text(tail),
         {:ok, <<head::binary-size(17), plain::binary>>} <- Edge.Rsa.open(sealed),
         {:version, @version, _} <- {:version, version, binary_part(head, 0, 16)},
         {:ok, session, after_session} <- text(plain),
         {:ok, character, _} <- text(after_session) do
      before = binary_part(body, 0, byte_size(body) - 128 - byte_size(after_seal))

      swap = fn ticket when byte_size(ticket) == byte_size(session) ->
        sealed = Edge.Rsa.seal(<<head::binary, string(ticket)::binary, after_session::binary>>)
        <<prelude::binary, blocks::little-16, sequence::binary, before::binary, sealed::binary, after_seal::binary>>
      end

      {:ok, %{session: session, character: character, swap: swap, rest: rest}}
    else
      {:version, _, key} -> {:outdated, key}
      _ -> :error
    end
  end

  defp read_first(_, packet) when byte_size(packet) <= @longest_first_packet + 6, do: :more
  defp read_first(_, _), do: :error

  @doc "Why somebody is not let in, as the first words of the world: packets are numbered there."
  def dismissal(key, text) do
    <<blocks::binary-size(2), _sum::32, sealed::binary>> = answer(key, [@dismissed, string(text), 0])
    <<blocks::binary, 0::32, sealed::binary>>
  end

  # ---- pieces

  defp text(<<size::little-16, text::binary-size(size), rest::binary>>), do: {:ok, text, rest}
  defp text(_), do: :error

  defp string(text), do: <<byte_size(text)::little-16, text::binary>>

  @doc "What a person reads travels in Latin-1."
  def latin1(text) do
    case :unicode.characters_to_binary(text, :utf8, :latin1) do
      latin when is_binary(latin) -> latin
      _ -> for <<sign::utf8 <- text>>, into: "", do: if(sign < 256, do: <<sign>>, else: "?")
    end
  end

  @doc "The other way: every sequence of bytes is some Latin-1 text."
  def from_latin1(bytes), do: :unicode.characters_to_binary(bytes, :latin1, :utf8)

  @delta 0x9E3779B9
  @mask 0xFFFFFFFF

  def encrypt(key, data) do
    rounds = rounds(key)
    for <<a::little-32, b::little-32 <- data>>, into: <<>>, do: encrypt(rounds, a, b)
  end

  defp encrypt([], a, b), do: <<a::little-32, b::little-32>>

  defp encrypt([{first, second} | rounds], a, b) do
    a = a + bxor(bxor(b <<< 4, b >>> 5) + b, first) &&& @mask
    b = b + bxor(bxor(a <<< 4, a >>> 5) + a, second) &&& @mask
    encrypt(rounds, a, b)
  end

  defp rounds(<<k0::little-32, k1::little-32, k2::little-32, k3::little-32>>) do
    key = {k0, k1, k2, k3}

    for round <- 0..31 do
      sum = round * @delta &&& @mask
      next = sum + @delta &&& @mask
      {sum + elem(key, sum &&& 3) &&& @mask, next + elem(key, next >>> 11 &&& 3) &&& @mask}
    end
  end
end

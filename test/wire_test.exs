defmodule Edge.WireTest do
  use ExUnit.Case, async: true
  import Bitwise
  alias Edge.{Rsa, Wire}

  @key <<0x01234567::little-32, 0x89ABCDEF::little-32, 0xDEADBEEF::little-32, 0x00C0FFEE::little-32>>

  defp string(text), do: <<byte_size(text)::little-16, text::binary>>
  defp seal(plain), do: Rsa.seal(plain <> :binary.copy(<<7>>, 127 - byte_size(plain)))

  defp login(options \\ []) do
    secret = options[:secret] || @key <> string(options[:account] || "a@b.c") <> string(options[:password] || "senha")

    body =
      <<options[:opcode] || 1, 10::little-16, options[:version] || 1532::little-16, 0::17*8>> <>
        seal(secret) <> "and more"

    framed(body, options[:sum] || :erlang.adler32(body))
  end

  defp framed(body, sum), do: <<byte_size(body) + 4::little-16, sum::little-32, body::binary>>

  defp entrance(session, options \\ []) do
    secret = @key <> <<0>> <> string(session) <> string("Fulano de Tal") <> <<123::little-32, 9>>

    head =
      <<0x0A, 10::little-16, options[:version] || 1532::little-16, 1532::little-32>> <>
        string("1532") <> string("hash") <> <<0>>

    body = head <> (options[:sealed] || seal(secret))
    padding = 7 - rem(byte_size(body), 8)
    body = <<padding, body::binary, 0::size(padding)-unit(8)>>
    "Canary\n" <> <<div(byte_size(body), 8)::little-16, 0::32, body::binary>>
  end

  # The client's half of the cipher, written from its side.
  defp decrypt(<<k0::little-32, k1::little-32, k2::little-32, k3::little-32>>, data) do
    key = {k0, k1, k2, k3}

    for <<a::little-32, b::little-32 <- data>>, into: <<>> do
      {a, b, 0} =
        Enum.reduce(1..32, {a, b, 0xC6EF3720}, fn _, {a, b, sum} ->
          b = b - bxor(bxor(a <<< 4, a >>> 5) + a, sum + elem(key, sum >>> 11 &&& 3)) &&& 0xFFFFFFFF
          sum = sum - 0x9E3779B9 &&& 0xFFFFFFFF
          a = a - bxor(bxor(b <<< 4, b >>> 5) + b, sum + elem(key, sum &&& 3)) &&& 0xFFFFFFFF
          {a, b, sum}
        end)

      <<a::little-32, b::little-32>>
    end
  end

  defp opened(<<blocks::little-16, sum::little-32, sealed::binary>>) do
    assert byte_size(sealed) == blocks * 8
    assert :erlang.adler32(sealed) == sum
    <<padding, rest::binary>> = decrypt(@key, sealed)
    assert padding < 8
    binary_part(rest, 0, byte_size(rest) - padding)
  end

  describe "login" do
    test "reads who asks" do
      assert {:ok, %{key: @key, account: "a@b.c", password: "senha"}} = Wire.read_login(login())
    end

    test "keeps the bytes of a password as they came" do
      assert {:ok, %{password: <<0xE7, 0xE3, 0>>}} = Wire.read_login(login(password: <<0xE7, 0xE3, 0>>))
    end

    test "waits for the rest of a packet cut anywhere" do
      whole = login()
      for size <- 0..(byte_size(whole) - 1), do: assert(Wire.read_login(binary_part(whole, 0, size)) == :more)
    end

    test "refuses what is not a login" do
      assert Wire.read_login(login(opcode: 2)) == :error
      assert Wire.read_login(login(version: 860)) == :error
      assert {:outdated, <<_::binary-size(16)>>} = Wire.read_login(login(version: 1525))
      assert Wire.read_login(login(sum: 1)) == :error
      assert Wire.read_login(<<0, 0>>) == :error
      assert Wire.read_login(<<3::little-16, "abc">>) == :error
      assert Wire.read_login(<<0xFFFF::little-16, "abc">>) == :error
      assert Wire.read_login(framed("", 1)) == :error
      assert Wire.read_login(framed(<<1>>, :erlang.adler32(<<1>>))) == :error
    end

    test "refuses texts longer than the block they are in" do
      assert Wire.read_login(login(secret: @key <> <<200::little-16, "abc">>)) == :error
      assert Wire.read_login(login(secret: @key <> string("a@b.c") <> <<0xFFFF::little-16>>)) == :error
    end

    test "refuses a block sealed for somebody else" do
      body = <<1, 10::little-16, 1532::little-16, 0::17*8, 255::8, 0::127*8>>
      assert Wire.read_login(framed(body, :erlang.adler32(body))) == :error
    end

    test "answers an error the client can open" do
      assert opened(Wire.refusal(@key, "Invalid email.")) == <<0x0B>> <> string("Invalid email.")
    end

    test "answers the list of characters as the world does" do
      list = %{
        motd: "3\nOi",
        session: "abc",
        world: "Mundo",
        host: "127.0.0.1",
        port: 7372,
        names: ["Ana", "Zé" |> Wire.latin1()]
      }

      assert opened(Wire.characters(@key, list)) ==
               <<0x14>> <>
                 string("3\nOi") <>
                 <<0x28>> <>
                 string("abc") <>
                 <<0x64, 1, 0>> <>
                 string("Mundo") <>
                 string("127.0.0.1") <>
                 <<7372::little-16, 0>> <>
                 <<2, 0>> <> string("Ana") <> <<0>> <> string(<<"Z", 0xE9>>) <> <<0, 1, 0::32>>
    end

    test "answers of every length are whole blocks" do
      for size <- 0..16, do: assert(<<0x0B, _::binary>> = opened(Wire.refusal(@key, String.duplicate("x", size))))
    end

    test "sends no more characters than fit in the count" do
      list = %{motd: nil, session: "", world: "", host: "", port: 1, names: List.duplicate("A", 300)}
      assert <<0x28, 0, 0, 0x64, 1, 0, 0, 0, 0, 0, 1, 0, 0, 255, _::binary>> = opened(Wire.characters(@key, list))
    end

    test "tells a page from before an update why it is not let in" do
      assert Wire.read_entrance(entrance("abc", version: 1525)) == {:outdated, @key}
      assert Wire.read_entrance(entrance("abc", version: 860)) == :error
      <<blocks::little-16, 0::32, sealed::binary>> = Wire.dismissal(@key, "Reload.")
      assert byte_size(sealed) == blocks * 8

      assert opened(<<blocks::little-16, :erlang.adler32(sealed)::little-32, sealed::binary>>) ==
               <<0x14>> <> string("Reload.") <> <<0>>
    end
  end

  describe "entrance" do
    test "reads the session and the character, and keeps what comes after" do
      assert {:ok, %{session: "0123456789", character: "Fulano de Tal", rest: "more"}} =
               Wire.read_entrance(entrance("0123456789") <> "more")
    end

    test "swaps the session and touches nothing else" do
      stream = entrance("0123456789")
      {:ok, %{swap: swap}} = Wire.read_entrance(stream)
      assert swap.("0123456789") == stream
      assert swap.("abcdefghij") == entrance("abcdefghij")
    end

    test "waits for the rest of a packet cut anywhere" do
      whole = entrance("0123456789")
      for size <- 0..(byte_size(whole) - 1), do: assert(Wire.read_entrance(binary_part(whole, 0, size)) == :more)
    end

    test "refuses what is not an entrance" do
      assert Wire.read_entrance(String.duplicate("x", 65)) == :error
      assert Wire.read_entrance("Canary\n" <> <<0, 0>>) == :error
      assert Wire.read_entrance("Canary\n" <> <<0xFFFF::little-16>>) == :error
      assert Wire.read_entrance("Canary\n" <> <<1::little-16, 0::32, 0::64>>) == :error
      assert Wire.read_entrance(entrance("", sealed: <<255, 0::127*8>>)) == :error
      assert Wire.read_entrance(entrance("", sealed: "short")) == :error
    end
  end

  test "never raises on noise, nor on a good packet with a wrong byte" do
    :rand.seed(:exsss, {1, 2, 3})

    for _ <- 1..3000 do
      noise = :rand.bytes(:rand.uniform(700))
      assert Wire.read_login(noise) in [:more, :error]
      assert Wire.read_entrance("x\n" <> noise) in [:more, :error]
    end

    for {whole, read} <- [{login(), &Wire.read_login/1}, {entrance("0123456789"), &Wire.read_entrance/1}],
        at <- 0..(byte_size(whole) - 1) do
      <<before::binary-size(at), byte, rest::binary>> = whole
      result = read.(<<before::binary, bxor(byte, 0x55), rest::binary>>)
      assert result in [:more, :error] or match?({:ok, _}, result)
    end
  end

  test "text goes to Latin-1 whatever it is" do
    assert Wire.latin1("Você") == <<"Voc", 0xEA>>
    assert Wire.latin1("a🙂b") == "a?b"
    assert Wire.from_latin1(<<"Voc", 0xEA>>) == "Você"
  end
end

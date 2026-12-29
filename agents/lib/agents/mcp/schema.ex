defmodule Agents.Mcp.Schema do
  @moduledoc """
  What a tool takes: written once with the functions here, told to the client as JSON
  Schema, and checked against what it sends. Clients know these schemas from the gateway,
  so both have to come out the same (test/mcp/spoken.json).
  """

  # The numbers JavaScript can count.
  @most 9_007_199_254_740_991

  def text(more \\ []), do: node("string", more)
  def number(more \\ []), do: node("number", more)
  def whole(more \\ []), do: node("integer", Keyword.merge([minimum: -@most, maximum: @most], more))
  def flag, do: node("boolean", [])
  def one_of(words), do: node("string", enum: words)
  def list(items, more \\ []), do: node("array", [items: items] ++ more)
  def either(nodes), do: %{anyOf: nodes}
  def exactly(word), do: node("string", const: word)
  @doc "A name or a number."
  def reference, do: %{type: ["string", "number"]}
  def item, do: about(reference(), ~s(item name or id, e.g. "health potion" or 266))
  def object(fields), do: node("object", properties: fields)
  @doc "An object with whatever is in it."
  def anything, do: node("object", propertyNames: %{type: "string"}, additionalProperties: %{})

  def optional(node), do: Map.put(node, :optional, true)
  def optional(node, about), do: node |> about(about) |> optional()
  def default(node, value), do: Map.put(node, :default, value)
  def about(node, text), do: Map.put(node, :description, text)

  @doc "The place on the map that many tools take."
  def place do
    [
      x: optional(whole(), "map x"),
      y: optional(whole(), "map y"),
      z: optional(whole(), "floor: 7 is ground level, higher is deeper underground")
    ]
  end

  defp node(type, more), do: Map.new([type: type] ++ more)

  # ---- for the client

  def tell(fields), do: [{"$schema", "http://json-schema.org/draft-07/schema#"} | written(object(fields))]

  defp written(%{properties: fields} = node) do
    required = for {name, field} <- fields, !field[:optional] and !is_map_key(field, :default), do: name
    properties = if fields == [], do: %{}, else: for({name, field} <- fields, do: {name, written(field)})

    [
      type: "object",
      properties: properties,
      required: if(required != [], do: required),
      description: node[:description]
    ]
  end

  defp written(%{items: items} = node), do: node |> plain() |> Keyword.put(:items, written(items))
  defp written(%{anyOf: nodes} = node), do: node |> plain() |> Keyword.put(:anyOf, Enum.map(nodes, &written/1))
  defp written(node), do: plain(node)
  defp plain(node), do: node |> Map.delete(:optional) |> Map.to_list()

  # ---- for what it sends

  @doc """
  `{:ok, arguments}`, a map with what was given and the defaults and without what nobody
  asked for, or `{:error, issues}`, a line for each, in the words the gateway uses.
  """
  def check(fields, given) do
    with {:error, issues} <- check(object(fields), given, []), do: {:error, Enum.map(issues, &told/1)}
  end

  @doc "The same for a program, which gets an error for a name nobody knows, and one line for all."
  def check_strictly(fields, given) do
    unknown = for {name, _} <- given, not Enum.any?(fields, fn {field, _} -> to_string(field) == name end), do: name
    names = Enum.map_join(unknown, ", ", &~s("#{&1}"))
    unknown = if unknown != [], do: [{[], "Unrecognized key#{if length(unknown) > 1, do: "s"}: #{names}"}], else: []

    case {check(object(fields), given, []), unknown} do
      {{:ok, arguments}, []} -> {:ok, arguments}
      {{:ok, _}, issues} -> {:error, in_one_line(issues)}
      {{:error, issues}, unknown} -> {:error, in_one_line(issues ++ unknown)}
    end
  end

  defp in_one_line(issues) do
    Enum.map_join(issues, "; ", fn {path, message} ->
      "#{if path == [], do: "arguments", else: Enum.join(path, ".")} #{message}"
    end)
  end

  defp check(%{properties: fields}, given, path) when is_map(given) do
    results =
      for {name, field} <- fields, checked = field(field, Map.fetch(given, to_string(name)), path ++ [name]) do
        {name, checked}
      end

    case for {_, {:error, issues}} <- results, issue <- issues, do: issue do
      [] -> {:ok, Map.new(results, fn {name, {:ok, value}} -> {name, value} end)}
      issues -> {:error, issues}
    end
  end

  defp check(%{additionalProperties: _}, given, _) when is_map(given), do: {:ok, given}

  defp check(%{items: items} = node, given, path) when is_list(given) do
    results = for {one, at} <- Enum.with_index(given), do: check(items, one, path ++ [at])

    case for({:error, issues} <- results, issue <- issues, do: issue) ++ sizes(node, length(given), path) do
      [] -> {:ok, for({:ok, one} <- results, do: one)}
      issues -> {:error, issues}
    end
  end

  defp check(%{anyOf: nodes}, given, path) do
    Enum.find_value(nodes, {:error, [issue(path, "Invalid input")]}, fn node ->
      with {:error, _} <- check(node, given, path), do: nil
    end)
  end

  defp check(%{const: word}, given, path) do
    if given == word, do: {:ok, given}, else: {:error, [issue(path, "Invalid input")]}
  end

  defp check(%{enum: words}, given, path) do
    if given in words do
      {:ok, given}
    else
      words = Enum.map_join(words, "|", &~s("#{&1}"))
      {:error, [issue(path, "Invalid option: expected one of #{words}")]}
    end
  end

  defp check(%{type: ["string", "number"]}, given, _) when is_binary(given) or is_number(given), do: {:ok, given}
  defp check(%{type: ["string", "number"]}, _, path), do: {:error, [issue(path, "Invalid input")]}
  defp check(%{type: "boolean"}, given, _) when is_boolean(given), do: {:ok, given}

  defp check(%{type: "string"} = node, given, path) when is_binary(given) do
    if node[:pattern] && !Regex.match?(Regex.compile!(node.pattern), given),
      do: {:error, [issue(path, "Invalid string: must match pattern /#{node.pattern}/")]},
      else: sized(node, given, String.length(given), path)
  end

  defp check(%{type: "number"} = node, given, path) when is_number(given), do: sized(node, given, given, path)
  defp check(%{type: "integer"} = node, given, path) when is_integer(given), do: sized(node, given, given, path)

  defp check(%{type: "integer"} = node, given, path) when is_float(given) do
    if trunc(given) == given,
      do: sized(node, trunc(given), given, path),
      else: {:error, [issue(path, "Invalid input: expected int, received number")]}
  end

  defp check(%{additionalProperties: _}, given, path),
    do: {:error, [issue(path, "Invalid input: expected record, received #{received(given)}")]}

  defp check(%{type: type}, given, path) do
    type = if type == "integer", do: "number", else: type
    {:error, [issue(path, "Invalid input: expected #{type}, received #{received(given)}")]}
  end

  # What is not there and need not be is false.
  defp field(%{default: value}, :error, _), do: {:ok, value}
  defp field(%{optional: true}, :error, _), do: false
  defp field(node, :error, path), do: check(node, :undefined, path)
  defp field(node, {:ok, given}, path), do: check(node, given, path)

  defp sized(node, given, size, path) do
    with [] <- sizes(node, size, path), do: {:ok, given}, else: (issues -> {:error, issues})
  end

  defp sizes(node, size, path) do
    {what, unit} =
      case node.type do
        "string" -> {"string to have ", " characters"}
        "array" -> {"array to have ", " items"}
        _ -> {"number to be ", ""}
      end

    least = node[:minimum] || node[:minLength]
    most = node[:maximum] || node[:maxLength] || node[:maxItems]

    if(least && size < least,
      do: [issue(path, "Too small: expected #{what}>=#{least}#{unit}")],
      else: []
    ) ++
      if(most && size > most, do: [issue(path, "Too big: expected #{what}<=#{most}#{unit}")], else: [])
  end

  defp issue(path, message), do: {path, message}

  # `Invalid input at buy[0].item`
  defp told({[], message}), do: message

  defp told({[first | path], message}) do
    "#{message} at #{first}" <> Enum.map_join(path, &if(is_integer(&1), do: "[#{&1}]", else: ".#{&1}"))
  end

  defp received(:undefined), do: "undefined"
  defp received(nil), do: "null"
  defp received(given) when is_binary(given), do: "string"
  defp received(given) when is_boolean(given), do: "boolean"
  defp received(given) when is_number(given), do: "number"
  defp received(given) when is_list(given), do: "array"
  defp received(_), do: "object"
end

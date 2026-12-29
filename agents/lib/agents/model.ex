defmodule Agents.Model do
  @moduledoc """
  The cheap language model behind the characters. As long as there is a gateway it is asked
  through it, which holds the key and the one ledger of the day, so that two services never
  spend two budgets. Without one (`gateway: nil`) this asks by itself, with `Agents.Ledger`
  for the budget and `Agents.Sage` for whoever knows the wiki. Without an answer the caller
  goes on by rule.
  """
  require Logger
  alias Agents.{Gateway, Ledger, Sage}

  # The gateway gives up on the model after 25 seconds, and may look for a way before.
  @timeout 27_000
  @lookup_timeout 60_000
  @patience 25_000

  @doc """
  The answer as a map, or nil when there is none. Without a gateway `options` count:
  `for_person`, false for what characters want for themselves, and the `temperature`.
  """
  def ask(system, prompt, tools, options \\ [])

  def ask(system, prompt, %{gateway: nil}, options) do
    with turn when turn != nil <- Ledger.turn(Keyword.get(options, :for_person, true)) do
      {answer, cost} = request(system, prompt, Keyword.get(options, :temperature, 0.9))
      Ledger.settle(turn, answer != nil, cost)
      answer
    end
  end

  def ask(system, prompt, %{gateway: gateway, key: key}, _) do
    case Gateway.post(gateway <> "/ask", %{key: key, system: system, prompt: prompt}, @timeout) do
      {:ok, %{"answer" => %{} = answer}} -> answer
      _ -> nil
    end
  end

  @doc """
  What the wiki and this server know about a question, in the words of the model, or nil.
  `question` has the `:question`, the `:lookups`, the `:asker`, the `:talk` so far and
  where the asker wants `:to` go.
  """
  def look_up(question, %{gateway: nil} = tools), do: Sage.answer(question, &ask(&1, &2, tools, temperature: 0.2))

  def look_up(question, %{gateway: gateway, key: key}) do
    case Gateway.post(gateway <> "/sage", Map.put(question, :key, key), @lookup_timeout) do
      {:ok, %{"answer" => answer}} when is_binary(answer) and answer != "" -> answer
      _ -> nil
    end
  end

  # ---- without a gateway

  # `{answer, cost}`: no answer is nil, and so is a cost that nobody knows.
  defp request(system, prompt, temperature) do
    settings = Application.fetch_env!(:canary_agents, :model)

    body = %{
      model: settings[:name],
      temperature: temperature,
      max_tokens: 500,
      usage: %{include: true},
      reasoning: %{enabled: false},
      response_format: %{type: "json_object"},
      messages: [%{role: "system", content: system}, %{role: "user", content: prompt}]
    }

    # Read only when it is needed: what a process keeps may be written down when it dies.
    key = settings[:key_file] |> File.read!() |> String.trim()
    headers = [{"content-type", "application/json"}, {"authorization", "Bearer " <> key}]
    request = Finch.build(:post, settings[:url] <> "/chat/completions", headers, JSON.encode_to_iodata!(body))

    case Finch.request(request, Agents.Http, receive_timeout: @patience, request_timeout: @patience) do
      {:ok, %{status: 200, body: reply}} -> understand(JSON.decode(reply))
      {:ok, %{status: status}} -> {nothing("HTTP #{status}"), 0}
      # In the words of an error there could be a part of the request.
      {:error, %{reason: reason}} when is_atom(reason) -> {nothing(reason), nil}
      {:error, %error{}} -> {nothing(inspect(error)), nil}
    end
  end

  defp understand({:ok, %{} = reply}) do
    cost = with %{"usage" => %{"cost" => cost}} when is_number(cost) <- reply, do: cost, else: (_ -> nil)

    # Some put a fence around it.
    with %{"choices" => [%{"message" => %{"content" => text}} | _]} when is_binary(text) <- reply,
         [json] <- Regex.run(~r/\{.*\}/s, text),
         {:ok, %{} = answer} <- JSON.decode(json) do
      {answer, cost}
    else
      _ -> {nothing("not what was asked for"), cost}
    end
  end

  defp understand(_), do: {nothing("nonsense"), nil}

  defp nothing(why) do
    Logger.warning("[model] no answer: #{why}")
    nil
  end
end

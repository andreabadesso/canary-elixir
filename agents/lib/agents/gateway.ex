defmodule Agents.Gateway do
  @moduledoc "Requests to the TypeScript gateway on this machine."

  @doc "`{:ok, reply}`, `:nobody` when it did not even read the request, or `{:lost, why}`."
  def post(url, body, timeout) do
    request = Finch.build(:post, url, [{"content-type", "application/json"}], JSON.encode_to_iodata!(body))

    case Finch.request(request, Agents.Http, receive_timeout: timeout) do
      {:ok, %{status: 200, body: reply}} -> with {:error, _} <- JSON.decode(reply), do: {:lost, "nonsense"}
      {:ok, %{status: status}} -> {:lost, "HTTP #{status}"}
      {:error, %{reason: :econnrefused}} -> :nobody
      {:error, error} -> {:lost, Exception.message(error)}
    end
  end
end

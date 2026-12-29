defmodule Agents.Hunting.Recording do
  @moduledoc "Hunts played in the gateway's simulator, written by parity/brain.ts. BRAIN_SCENES names a longer one."
  import ExUnit.Assertions
  alias Agents.Hunting.{Brain, Breed, Ground}

  @words ~w(front near back hold leader mage druid paladin knight monk walk cast rune drink attack)

  def path, do: System.get_env("BRAIN_SCENES") || Path.join(__DIR__, "brain.json.gz")
  def hunts, do: path() |> File.read!() |> :zlib.gunzip() |> JSON.decode!()

  def tile([x, y]), do: {x, y}
  def tile(nil), do: nil
  def word(word) when word in @words, do: String.to_atom(word)
  def word(other), do: other
  def atoms(map), do: Map.new(map, fn {key, value} -> {String.to_atom(key), value} end)

  @doc "The brain that played it, before it saw anything."
  def brain(hunt) do
    duties =
      for {role, duty} <- hunt["duties"], into: %{} do
        {word(role),
         Map.new(atoms(duty), fn {key, value} -> {key, if(key == :spot, do: tile(value), else: word(value))} end)}
      end

    %{plain_brain(hunt) | duties: duties, avoid: MapSet.new(hunt["avoid"]), focus: tile(hunt["focus"])}
  end

  @doc "The same, without duties and advice."
  def plain_brain(hunt) do
    dens = for den <- hunt["dens"], do: %{at: tile(den["at"]), name: den["name"]}
    breeds = Map.new(hunt["breeds"], &{&1["name"], breed(&1)})
    Brain.new(ground(hunt["ground"]), dens, &breeds[&1], atoms(hunt["params"]))
  end

  defp breed(given) do
    breed = Breed.of(atoms(given["monster"]), Enum.map(given["attacks"], &atoms/1))
    assert_in_delta breed.close, given["close"], 1.0e-9
    assert_in_delta breed.far, given["far"], 1.0e-9
    assert breed.reach == given["reach"]
    breed
  end

  def ground(%{"x0" => x0, "y0" => y0, "z" => z, "width" => width, "height" => height} = given) do
    Ground.new(x0, y0, z, width, height, fn x, y ->
      index = (y - y0) * width + x - x0
      {:binary.at(given["walkable"], index) == ?1, :binary.at(given["opaque"], index) == ?1}
    end)
  end

  def scene(given) do
    %{
      now: given["now"],
      units: for(unit <- given["units"], do: %{atoms(unit) | at: tile(unit["at"]), role: word(unit["role"])}),
      foes: for(foe <- given["foes"], do: %{atoms(foe) | at: tile(foe["at"])}),
      others: Enum.map(given["others"], &tile/1)
    }
  end

  def order(given) do
    Map.new(atoms(given), fn
      {:path, path} -> {:path, Enum.map(path, &tile/1)}
      {:at, at} -> {:at, tile(at)}
      {:do, what} -> {:do, word(what)}
      other -> other
    end)
  end
end

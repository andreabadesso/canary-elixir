defmodule Agents.SageTest do
  use ExUnit.Case
  alias Agents.Sage
  alias Atlas.WikiBaker

  @moduletag :tmp_dir
  @thais {100, 100, 7}
  @aldo %{name: "Aldo", level: 20, vocation: "Elite Knight", pos: %{"x" => 100, "y" => 100, "z" => 7}}

  # The field, and an attic that only a captain's boat or a grate leads to.
  setup_all do
    FakeAtlas.share(links: [{"rope", {108, 104, 7}, {108, 96, 6}}], people: [{"Naji", "banker", {103, 98, 7}}])
  end

  setup %{tmp_dir: directory} do
    rows = [
      [1, "Rat Cellar", "", "Way", "Down the ladder."],
      [2, "Cheese Quest", "", "", "Bring cheese to the rats."],
      [3, "Rat King", "", "", "He rules the rats."],
      [4, "Lost Place", "", "", "Nobody knows."]
    ]

    names = for [id, title | _] <- rows, do: [title, id]

    hunts = [
      ["Rat Cellar", "Thais", "Below the shop.", 12, 14, 20, "Bad", "Bad"],
      ["Old Mine", nil, "In the hills.", 18, nil, nil, "Very Good", nil],
      ["Deep Mine", "Thais", "Deeper.", 21, nil, nil, "Good", "Good"],
      ["Far Too Deep", "Thais", "No.", 22, 8, 8, "Good", "Good"]
    ]

    spots = [
      ["Rat Cellar", 108, 96, 6, nil, nil],
      ["Rat King", nil, nil, nil, "Rat", nil],
      ["Cheese Quest", nil, nil, nil, nil, "Thais"]
    ]

    WikiBaker.bake(rows, names, hunts, spots, Path.join(directory, "wiki.bin"))
    start_supervised!({Agents.Guide, []})
    before = Application.get_env(:canary_agents, :atlas)
    Application.put_env(:canary_agents, :atlas, directory)
    on_exit(fn -> Application.put_env(:canary_agents, :atlas, before || "") end)
  end

  defp ask(question) do
    test = self()
    question = Map.merge(%{question: "oi?", lookups: [], asker: @aldo, talk: [], to: nil}, question)

    answer =
      Sage.answer(question, fn system, prompt -> send(test, {:asked, system, prompt}) && %{"say" => " É  ali. "} end)

    assert_received {:asked, system, prompt}
    {answer, system, prompt}
  end

  test "the leader of a party hears where to hunt, too" do
    {answer, _, prompt} = ask(%{question: "onde eu caço?", asker: %{@aldo | vocation: :paladin}})
    assert answer == "É ali."
    assert prompt =~ "Aldo, paladin level 20"
    assert prompt =~ "Rat Cellar (Thais): level 14+ para paladin"
  end

  test "a question is searched once and answered once" do
    {answer, system, prompt} =
      ask(%{question: "e os \"ratos\"?", lookups: ["cheese"], talk: ["Aldo: oi", "Zeca: opa"]})

    assert answer == "É ali."
    assert system =~ ~r/\AVocê é um jogador experiente.*Responda só JSON: \{"say":"\.\.\."\}\z/s

    assert prompt == """
           Quem pergunta: Aldo, Elite Knight level 20, está em: no centro de Thais.

           Dados do servidor: experiência 50x, skill 20x, magia 20x, loot 2x; todo mundo é premium.

           Trechos da TibiaWiki:
           [Cheese Quest] Bring cheese to the rats.

           Conversa até aqui:
           Aldo: oi
           Zeca: opa

           Pergunta: "e os \\"ratos\\"?"\
           """
  end

  test "whoever asks where to hunt hears of places for the level, the best ones first" do
    {_, _, prompt} = ask(%{question: "onde caçar?"})
    [_, _, hunts, passages | _] = String.split(prompt, "\n\n")

    assert hunts == """
           Lugares de caça que a wiki recomenda para esse level e vocação:
           Old Mine (?): level 18+ para knight, exp Very Good, loot ?. In the hills.
           Deep Mine (Thais): level 21+ para knight, exp Good, loot Good. Deeper.
           Rat Cellar (Thais): level 12+ para knight, exp Bad, loot Bad. Below the shop.\
           """

    assert passages == "Trechos da TibiaWiki:\nnenhum"
    assert Sage.hunts(20, "Master Sorcerer") |> length() == 1
  end

  test "whoever wants to go somewhere is told the way" do
    {_, _, prompt} = ask(%{question: "bora", to: "rat cellar"})

    assert [_, facts, way, "Trechos da TibiaWiki:\n[Rat Cellar / Way] Down the ladder." <> _ | _] =
             String.split(prompt, "\n\n")

    assert facts =~ "Dados do servidor"
    assert way =~ "Rat Cellar fica no centro de Thais, 1 andar acima do chão. Caminho calculado"

    assert way =~
             ~r/\(\d+ passos, 0 gold de passagem, precisa de rope\): 1\) anda uns 8 quadrados para norte e leste, 1 andar acima, até Rat Cellar\.$/
  end

  test "a place is a town, a person, a spot of the wiki or where its monster lives" do
    assert %{name: "Thais", town: "Thais", about: false, at: @thais} = Sage.locate("thais", {130, 100, 7})
    assert %{name: "Naji", at: {103, 98, 7}} = Sage.locate("naji", @thais)
    assert %{name: "Rat Cellar", at: {108, 96, 6}, about: false} = Sage.locate("the rat cellar", @thais)
    assert %{name: "Rat King", at: {_, _, 7}, about: true, town: nil} = Sage.locate("Rat King", @thais)
    assert %{name: "Cheese Quest, na região de Thais,", at: @thais, about: true} = Sage.locate("Cheese Quest", @thais)
    assert Sage.locate("Lost Place", @thais) == nil
    assert Sage.way("Lost Place", @thais) == nil
  end

  test "says so when there is no way" do
    assert Sage.way("Rat King", {140, 100, 7}) =~ ~r/\ARat King fica .* \(posição aproximada\)/
    assert Sage.way("Rat Cellar", {200, 200, 7}) =~ "O servidor não achou caminho"
  end
end

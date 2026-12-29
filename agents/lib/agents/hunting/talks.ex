defmodule Agents.Hunting.Talks do
  @moduledoc """
  What the leader and the companions agree on. Plain words are understood by rule;
  anything longer is translated once by the model into duties from a closed list, which
  the brain then keeps without asking anybody again.

  An agreement maps roles to duties, as `Agents.Hunting.Brain` knows them. An answer is
  `%{reply: _, by: _, everybody: _, duties: [_], lookup: [_], way: _}`: what to say and
  who says it, an order for all (`:wait`, `:follow`, `:retreat`, `:dismiss`, `:forget`,
  `:line`), changes of duties, and what to look up to answer a question about the game.
  """

  @roles ~w(knight druid paladin mage monk)a
  @posts ~w(front near back hold)a
  @everybody ~w(wait follow retreat dismiss forget line)a
  @fields ~w(post pull wait guard target spare)a

  @calls %{
    "knight" => :knight,
    "ek" => :knight,
    "kina" => :knight,
    "druid" => :druid,
    "druida" => :druid,
    "ed" => :druid,
    "paladin" => :paladin,
    "pala" => :paladin,
    "rp" => :paladin,
    "sorcerer" => :mage,
    "sorc" => :mage,
    "mago" => :mage,
    "ms" => :mage,
    "monk" => :monk
  }
  # Words that change nothing in an order.
  @fillers String.split(
             "ai aqui galera pessoal time todos todo mundo gente voces vcs comigo agora ja entao mano por favor pfv " <>
               "o a os as e ei fala fale diz pro pra para que vai va ir fica fique hein beleza blz"
           )

  @silence %{reply: "", by: nil, everybody: nil, duties: [], lookup: [], way: nil}

  @doc "Words without accents, capitals or marks."
  def plainly(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/[\x{300}-\x{36f}]/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z ]/u, " ")
    |> String.split()
    |> Enum.join(" ")
  end

  # ---- by rule

  @doc "Orders so plain that asking the model would only waste time, or nil."
  def by_rule(text, present) do
    plain = plainly(text)
    [first | rest] = words = String.split(plain, " ")
    alone = length(words) <= 4 and Enum.all?(rest, &(&1 in @fillers))

    cond do
      alone and first in ~w(tchau dispensados dispensado dispensa) ->
        all("", :dismiss)

      alone and first in ~w(para parem espera esperem fica fiquem) ->
        all("Beleza, espero aqui.", :wait)

      alone and first in ~w(segue sigam vem venham bora vamos vamo) ->
        all("To contigo.", :follow)

      alone and first in ~w(recua recuem corre corram foge fujam) ->
        all("Recuando!", :retreat)

      plain =~
          ~r/^(galera |gente )?(esquece|esquecam|cancela|zera) (tudo|os combinados|o combinado|o que a gente combinou|tudo (que|o que) a gente combinou)$/ ->
        all("Beleza, sem combinados.", :forget)

      # Walking into a companion already swaps places with it: there is nothing to arrange.
      plain =~
          ~r/^(knight |druida? |paladin |pala |mago |sorcerer |galera |gente )?(sai|sair|saiam|abre|abram)( todo mundo| todos)?( da| do| o)?( minha)? ?(frente|caminho|passagem)$/ ->
        %{@silence | reply: "Pode vir por cima, a gente troca de lugar contigo."}

      true ->
        post(words, present)
    end
  end

  defp all(reply, everybody), do: %{@silence | reply: reply, everybody: everybody}

  defp post(words, present) do
    who = for(word <- words, role = @calls[word], do: role) |> Enum.uniq()
    rest = words |> Enum.reject(&(is_map_key(@calls, &1) or &1 in @fillers)) |> Enum.join(" ")

    with [role] <- who, true <- role in present do
      cond do
        rest =~ ~r/^(na |a )?frente$/ -> duty(role, "Vou na frente. Me segue!", :front)
        rest =~ ~r/^(atras|la atras)$/ -> duty(role, "Fico atras.", :back)
        true -> nil
      end
    else
      _ -> nil
    end
  end

  defp duty(role, reply, post),
    do: %{@silence | reply: reply, by: Atom.to_string(role), duties: [%{who: [role], post: post, pull: 0}]}

  # ---- by the model

  @doc "The answer of the model, without what was not asked for. One bad field does not spoil the rest."
  def read(%{} = answer) do
    %{
      reply: text(answer["reply"], 200) || "",
      by: text(answer["by"], 40),
      everybody: one_of(answer["everybody"], @everybody),
      duties: for(%{"who" => who} = change when is_list(who) <- list(answer["duties"]), do: change(change)),
      lookup: lookup(answer["lookup"]),
      way: with("" <- text(answer["way"], 60) || "", do: nil)
    }
  end

  def read(_), do: %{@silence | reply: "Nao entendi. Fala mais simples, tipo: knight na frente."}

  defp change(change) do
    %{
      who: for(who <- change["who"], role = role(who), do: role),
      post: one_of(change["post"], @posts),
      pull: count(change["pull"]),
      wait: flag(change["wait"]),
      guard: if(change["guard"] == "leader", do: :leader, else: role(change["guard"])),
      target: text(change["target"], 40),
      spare: text(change["spare"], 40),
      reset: flag(change["reset"])
    }
  end

  defp role("sorcerer"), do: :mage
  defp role(word), do: one_of(word, @roles)

  defp one_of(word, known) when is_binary(word), do: Enum.find(known, &(Atom.to_string(&1) == word))
  defp one_of(_, _), do: nil

  defp list(list) when is_list(list), do: list
  defp list(_), do: []

  defp text(text, limit) when is_binary(text), do: if(String.length(text) <= limit, do: text)
  defp text(_, _), do: nil

  defp flag(flag) when is_boolean(flag), do: flag
  defp flag(_), do: nil

  defp count(number) when is_float(number) and trunc(number) == number, do: count(trunc(number))
  defp count(number) when number in 0..8, do: number
  defp count(_), do: nil

  defp lookup(list) when is_list(list) and length(list) <= 4,
    do: if(Enum.all?(list, &(text(&1, 80) != nil)), do: list, else: [])

  defp lookup(_), do: []

  # ---- what stays agreed

  @doc "The agreement after an answer; what was not mentioned stays. `spots` are where everybody stands, by role."
  def agree(old, answer, spots) do
    start = if answer.everybody == :forget, do: %{}, else: old

    for change <- answer.duties,
        who <- change.who,
        reduce: start,
        do: (all -> Map.put(all, who, bend(all, change, who, spots)))
  end

  defp bend(all, change, who, spots) do
    duty = if change[:reset], do: %{}, else: Map.get(all, who, %{})

    duty =
      if post = change[:post],
        do: duty |> put(:post, post) |> put(:spot, if(post == :hold, do: spots[who])),
        else: duty

    duty = if change[:pull] && who == :knight, do: put(duty, :pull, if(change.pull > 0, do: change.pull)), else: duty
    duty = if change[:wait] != nil, do: put(duty, :wait, change.wait || nil), else: duty
    duty = if change[:guard] && who == :druid, do: put(duty, :guard, change.guard), else: duty

    for key <- [:target, :spare], name = change[key], reduce: duty do
      duty -> put(duty, key, with("" <- name |> String.trim() |> String.downcase(), do: nil))
    end
  end

  defp put(duty, key, nil), do: Map.delete(duty, key)
  defp put(duty, key, value), do: Map.put(duty, key, value)

  @doc "Nobody stays put any more: whoever held a place is free to come along."
  def release(agreement), do: Map.new(agreement, fn {role, duty} -> {role, free(duty)} end)
  defp free(%{post: :hold} = duty), do: Map.drop(duty, [:post, :spot])
  defp free(duty), do: duty

  @doc "The agreement in a few words, for the model and for the report."
  def summary(agreement) do
    words =
      for role <- @roles, duty = agreement[role], said = say(duty), said != "", do: "#{role}: #{said}"

    if words == [], do: "nenhum", else: Enum.join(words, "; ")
  end

  defp say(duty), do: for(key <- @fields, value = duty[key], do: "#{key}=#{value}") |> Enum.join(" ")

  # ---- on disk, as the gateway writes it

  def to_json(agreement) do
    Map.new(agreement, fn {role, duty} ->
      {role, Map.new(duty, fn {key, value} -> {key, with({x, y} <- value, do: %{x: x, y: y})} end)}
    end)
  end

  def from_json(%{} = saved) do
    for {who, %{} = duty} <- saved, role = role(who), into: %{} do
      change = change(Map.put(duty, "who", []))
      kept = for key <- @fields, value = change[key], into: %{}, do: {key, value}
      kept = with %{"x" => x, "y" => y} <- duty["spot"], do: Map.put(kept, :spot, {x, y}), else: (_ -> kept)
      {role, kept}
    end
  end

  def from_json(_), do: %{}

  # ---- what the model is told

  @system ~S"""
          Você interpreta companheiros de caça em Tibia que obedecem ao líder, uma pessoa. Um programa cuida dos golpes, curas e passos; você só transforma o que o líder disse em combinados e responde como um companheiro.
          Responda só JSON: {"reply":"resposta curta, até 100 letras, em português informal","by":"vocação de quem responde","everybody":null,"lookup":[],"way":"","duties":[{"who":["knight"],"post":"front","pull":0,"wait":false,"guard":null,"target":null,"spare":null,"reset":false}]}
          Crie itens só para as vocações que o líder citou ou que ele chamou de "todos", "vocês", "galera"; quem não foi citado fica como está, e isso não precisa ser dito. Em who só entram companheiros presentes.
          Em cada item de duties, inclua só os campos que o líder quer mudar. Os outros combinados continuam valendo.
          - who: vocações entre as presentes (knight, druid, paladin, mage).
          - post: front = anda à frente do líder rumo aos monstros e espera por ele; near = junto do líder; back = mais atrás, longe dos monstros; hold = fica parado onde está agora.
          - pull: quantos monstros o knight vai buscar e trazer até o líder a cada vez; 0 para não puxar mais. Só o knight puxa.
          - wait: true = só ataca depois que o knight ou o líder estiver segurando os monstros.
          - guard: quem o druid cura primeiro: "leader" ou uma vocação.
          - target: nome em inglês do monstro que deve ser atacado primeiro. spare: monstro que não deve ser atacado. "" para esquecer.
          - reset: true = esquece todos os combinados de quem está em who.
          everybody vale para o grupo todo: "wait" parar, "follow" voltar a seguir, "retreat" recuar já, "dismiss" ir embora, "forget" esquecer todos os combinados, "line" ficar em fila ou nos pisos marcados de uma quest; null se não for o caso.
          """ <>
            Agents.Talk.lookup_rules() <>
            ~S"""
            Se for pergunta sobre a situação ou papo, responda com o que sabe da situação e deixe duties vazio. Se pedirem algo fora desta lista (por exemplo ficar em um quadrado exato), diga com sinceridade que não sabe fazer isso e ofereça o mais parecido. reply é a fala de quem está em by, na primeira pessoa ("vou na frente", não "o knight vai na frente"). Nunca prometa o que não está em duties. Se a fala claramente não é com vocês, deixe reply vazio.
            """
  def system, do: String.trim_trailing(@system)
end

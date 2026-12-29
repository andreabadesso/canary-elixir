defmodule Agents.Hunting.Strategist do
  @moduledoc """
  The only place of the hunt where a language model is asked anything. Every minute or
  so, or when something changes, it reads a short description of the map and the party and
  picks a plan from a closed list. The brain carries the plan out; without an answer it
  goes on by its own rules.
  """
  alias Agents.Hunting.{Brain, Params}
  import Agents.Hunting.Ground, only: [gap: 2]

  @every 75_000
  @after_change 12_000
  # Warnings are worth hearing only when they are rare.
  @quiet 180_000
  @lasts 150_000
  @retreats 10_000
  @normal %{stance: :normal, go: nil, avoid: [], retreat: false, say: nil}

  defstruct plan: @normal, calls: 0, asked_at: nil, until: nil, thinking: false, before: nil, spoke_at: nil

  @doc """
  Never waits. Answers `{question, strategist, brain}`: the question is nil, or `{system,
  prompt, areas}` for whoever asks the model and brings the answer to `decide/5`.
  """
  def consider(strategist, brain, scene, lead) do
    now = scene.now

    {strategist, brain} =
      if strategist.until && now > strategist.until,
        do: apply_plan(strategist, brain, @normal, [], now),
        else: {strategist, brain}

    signature = signature(scene, brain)
    changed = signature != strategist.before
    due = strategist.asked_at == nil or now - strategist.asked_at >= if(changed, do: @after_change, else: @every)

    if strategist.thinking or scene.foes == [] or not due do
      {nil, strategist, brain}
    else
      news =
        cond do
          strategist.before == nil -> "A caçada começou agora."
          changed -> "Algo mudou desde o último plano."
          true -> ""
        end

      around = areas(brain, lead.at, now)
      question = {system(), describe(scene, brain, lead, around, news), around}
      {question, %{strategist | before: signature, asked_at: now, thinking: true, calls: strategist.calls + 1}, brain}
    end
  end

  # What deserves a new look before the minute is over.
  defp signature(scene, brain) do
    weakest = scene.units |> Enum.map(&Brain.vigor/1) |> Enum.min()
    {scene.foes |> Enum.map(& &1.name) |> Enum.uniq() |> Enum.sort(), brain.mood == :flee, weakest < 45}
  end

  @doc "What the model said, or nil: `{warning or nil, strategist, brain}`."
  def decide(strategist, brain, answer, around, now) do
    strategist = %{strategist | thinking: false}

    case read(answer) do
      nil ->
        {nil, strategist, brain}

      plan ->
        {strategist, brain} = apply_plan(strategist, brain, plan, around, now)
        quiet = strategist.spoke_at == nil or now - strategist.spoke_at > @quiet

        if plan.say && (plan.retreat or plan.stance == :careful) && quiet,
          do: {plan.say, %{strategist | spoke_at: now}, brain},
          else: {nil, strategist, brain}
    end
  end

  defp apply_plan(strategist, brain, plan, around, now) do
    quiet = plan.stance == :normal and plan.avoid == [] and plan.go == nil
    focus = Enum.find(around, &(&1.letter == plan.go))
    brain = %{brain | avoid: MapSet.new(plan.avoid, &String.downcase/1), focus: focus && focus.at}
    brain = if plan.retreat, do: %{brain | retreat: now + @retreats}, else: brain
    {%{strategist | plan: plan, until: if(quiet, do: nil, else: now + @lasts)}, brain}
  end

  @doc "A plan from the closed list, or nil when the answer is not one."
  def read(%{} = answer) do
    %{
      stance: Enum.find([:careful, :bold], :normal, &(Atom.to_string(&1) == answer["stance"])),
      go:
        with(
          go when is_binary(go) <- answer["go"],
          [_ | _] = word <- String.graphemes(go),
          true <- length(word) <= 2,
          do: String.upcase(go),
          else: (_ -> nil)
        ),
      avoid: avoid(answer["avoid"]),
      retreat: answer["retreat"] == true,
      say:
        with(
          say when is_binary(say) <- answer["say"],
          true <- String.length(say) <= 110,
          say when say != "" <- String.trim(say),
          do: say,
          else: (_ -> nil)
        )
    }
  end

  def read(_), do: nil

  defp avoid(list) when is_list(list) and length(list) <= 6,
    do: if(Enum.all?(list, &(is_binary(&1) and String.length(&1) <= 40)), do: list, else: [])

  defp avoid(_), do: []

  @doc "Habits bent by the plan, never beyond the limits of each knob."
  def bend(params, :careful) do
    Params.within(%{
      params
      | heal: params.heal + 12,
        mend: params.mend + 10,
        flee: params.flee + 10,
        fear: params.fear * 1.5,
        lure: min(params.lure, 2),
        courage: params.courage * 0.6
    })
  end

  def bend(params, :bold),
    do: Params.within(%{params | fear: params.fear * 0.8, lure: params.lure + 1, courage: params.courage * 1.3})

  def bend(params, :normal), do: params

  # ---- what the model reads

  @doc "The dens around, gathered in a handful of areas with a letter each, the closest first."
  def areas(brain, from, now) do
    brain.dens
    |> Enum.filter(&(&1.breed != nil and Brain.fullness(brain, &1.key, now) > 0.3))
    |> Enum.sort_by(&gap(&1.at, from))
    |> gather(~w(A B C D E F), from)
  end

  defp gather([], _, _), do: []
  defp gather(_, [], _), do: []

  defp gather([%{at: at} | _] = dens, [letter | letters], from) do
    {group, rest} = Enum.split_with(dens, &(gap(&1.at, at) <= 8))

    area = %{
      letter: letter,
      at: at,
      monsters: tally(Enum.map(group, & &1.title)),
      experience: Enum.sum_by(group, & &1.breed.exp),
      harm: floor(Enum.reduce(group, 0, &(&2 + (&1.breed.close * 0.5 + &1.breed.far))) + 0.5),
      away: gap(from, at),
      side: side(from, at)
    }

    [area | gather(rest, letters, from)]
  end

  # How many of each, in the order they came.
  defp tally(names), do: names |> Enum.uniq() |> Enum.map(fn name -> {name, Enum.count(names, &(&1 == name))} end)

  defp side({fx, fy}, {x, y}) do
    {dx, dy} = {x - fx, y - fy}
    vertical = if abs(dy) > abs(dx) / 2, do: if(dy < 0, do: :norte, else: :sul)
    horizontal = if abs(dx) > abs(dy) / 2, do: if(dx < 0, do: :oeste, else: :leste)

    case {vertical, horizontal} do
      {nil, nil} -> "aqui"
      {nil, side} -> "#{side}"
      {side, nil} -> "#{side}"
      {:norte, :leste} -> "nordeste"
      {:norte, :oeste} -> "noroeste"
      {:sul, :leste} -> "sudeste"
      {:sul, :oeste} -> "sudoeste"
    end
  end

  def describe(scene, brain, lead, around, news) do
    pool = Enum.reduce(scene.units, 0, &(&2 + &1.max_hp + if(&1.shield, do: &1.max_mana, else: 0)))

    areas =
      Enum.map_join(around, "; ", fn area ->
        "#{area.letter}) #{list(area.monsters)}, a #{area.away} passos #{area.side}, dano #{area.harm}/s, exp #{area.experience}"
      end)

    Enum.join(
      [
        "Party: #{Enum.map_join(scene.units, "; ", &member/1)}.",
        "Vida e mana somadas do grupo: #{round_up(pool)}.",
        "Na tela agora: #{or_else(list(tally(Enum.map(scene.foes, & &1.name))), "nada")}. Situação: #{brain.mood}. #{news}",
        "Áreas por perto (dano por segundo se todos baterem juntos): #{or_else(areas, "nenhuma conhecida")}.",
        if(lead.guest,
          do: "A pessoa decide para onde ir; você decide a postura e avisa do perigo.",
          else: "Você escolhe a próxima área."
        )
      ],
      "\n"
    )
  end

  defp member(unit) do
    "#{unit.role}#{if unit.guest, do: " (pessoa, quem lidera)"} nível #{unit.level} vida #{percent(unit.hp, unit.max_hp)}%" <>
      if(unit.guest, do: "", else: " mana #{percent(unit.mana, max(1, unit.max_mana))}%")
  end

  defp list(monsters), do: Enum.map_join(monsters, ", ", fn {name, count} -> "#{count} #{name}" end)
  defp or_else("", other), do: other
  defp or_else(text, _), do: text
  defp percent(part, whole), do: round_up(100 * part / whole)
  defp round_up(number), do: floor(number + 0.5)

  defp system do
    ~S"""
    Você planeja a caçada de um grupo em Tibia. Um programa cuida de cada passo, golpe e cura; você só escolhe o plano.
    Regras: um grupo aguenta bem dano por segundo de até 10% da soma de vida e mana, e corre perigo acima de 20%. Não mande ninguém para área que passe disso. Recuar só se a vida estiver caindo e houver mais perigo que o grupo aguenta. Nunca recue em direção a uma área cheia.
    Responda só JSON: {"stance":"careful|normal|bold","go":"letra da área ou vazio","avoid":["nomes de monstros a evitar"],"retreat":false,"say":"aviso curto em português ao líder, só se houver perigo novo, dizendo o monstro e o lado; nunca cite letras de área nem números de dano; senão vazio"}\
    """
  end
end

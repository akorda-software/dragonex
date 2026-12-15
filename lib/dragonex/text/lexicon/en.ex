defmodule Dragonex.Text.Lexicon.En do
  @moduledoc """
  English vocabulary of `Dragonex.Text`: the same intent as
  `Dragonex.Text.Lexicon.Es`, written for English prose.

  Notable differences from the Castilian lexicon:

    * Questions carry no opening mark, so the parsers locate a question by
      its closing `?` and an interrogative/auxiliary opening word.
    * There are no clitics; one bounded adverb ("already", "quietly", any
      `-ly`) may sit between a PC's name and its verb instead.
    * "you" is both singular and plural. Only explicit plurals ("you all",
      "both of you") and singular decisions ("you decide to…") count as
      collective agency, so ordinary second-person narration of the human's
      own declared action ("You cross the bridge") is not cut.
    * Speech can be attributed name-first ("…," Lyra says) as well as
      verb-first ("…," says Lyra).
  """

  # ---------------------------------------------------------------- scrub

  @doc "English questions only close with `?`."
  def inverted_questions?, do: false

  @doc """
  English closes sentence punctuation inside the quotation (`"Wait." The
  door…`): a sentence ends there when the next one starts with a capital.
  """
  def closed_quote_boundary, do: ~r/(?<=[.!?…]["”])\s+(?=[\p{Lu}«“"])/u

  def fused_roll_words, do: "check|attack|roll|saving|save"

  @inline_hp_xy ~r/\b\d{1,4}\s*\/\s*\d{1,4}\s*(?:hp|pg|hit points?)\b/i
  @inline_bare_hp ~r/\b(?:\d{1,4}\s*(?:hp|hit points?)(?:\s+(?:left|remaining))?|hp\s*\d{1,4})\b/i
  @inline_points ~r/\b\d{1,4}\s*hit points?\b/i
  @inline_of_total ~r/\b\d{1,4}\s*(?:of|out of)\s*(?:(?:the|their|his|her|its|my|your|our)\s+)?\d{1,4}\s*(?:original\s+)?(?:hp|hit points?)\b/i
  @inline_ac ~r/\b(?:AC|CA)\s*(?::|=|is|of)?\s*\d{1,4}\b/
  @inline_ac_long ~r/\barmou?r class\s*(?::|=|is|of)?\s*\d{1,4}\b/i
  @stats_parens ~r/\([^)]*(?:\b(?:AC|HP)\b\s*(?:[:=]|\s*is\s*|\s*of\s*)?\s*\d|\d{1,4}\s*\/\s*\d{1,4})[^)]*\)/i
  @hp_left ~r/\b(?:hp|hit points)\s+(?:left|remaining)\b/i

  def inline_hp_xy, do: @inline_hp_xy
  def inline_bare_hp, do: @inline_bare_hp
  def inline_points, do: @inline_points
  def inline_of_total, do: @inline_of_total
  def inline_ac, do: @inline_ac
  def inline_ac_long, do: @inline_ac_long
  def stats_parens, do: @stats_parens

  # "hits it for 9 fire damage" → "hits it": the roll card already shows the figure.
  @inline_damage ~r/[^\S\n]*\bfor\s+\d{1,4}\s+(?:points?\s+of\s+)?(?:(?:fire|cold|acid|lightning|thunder|poison|necrotic|radiant|force|psychic|slashing|piercing|bludgeoning)\s+)?damage\b/iu
  def inline_damage, do: @inline_damage
  def hp_left, do: @hp_left

  @orphan_of ~r/\b\d{1,4}\s+(?:of|out of)\s*(?:\*\*)?\s*(?=\*\*|[.,;:!?…]|$)/u
  @dangling_stat ~r/[^\S\n]*\b(?:is left with|is down to|drops to|falls to|is at|(?:now|still|only)\s+at|has|with)[^\S\n]*(?:\*\*[^\S\n]*)?(?=\x{1}[^\S\n]*(?:\*\*)?[^\S\n]*(?:[.,;!?…]|$))/iu

  def orphan_of, do: @orphan_of
  def dangling_stat, do: @dangling_stat

  # r14 B-6: «will regain 1 HP in about an hour» lost its figure and read «will
  # regain in about an hour». A recovery verb keeps an object.
  @regain_stat ~r/\b((?:will |to )?(?:regain|regains|regaining|recover|recovers|recovering))[^\S\n]*(?:\*\*[^\S\n]*)?\x{1}/iu
  def regain_stat, do: {@regain_stat, "\\1 consciousness"}

  # r15 E #19: «scorching the burlap and leaving it at 14 of 20 HP» read
  # «…and leaving it.» once the figure went.
  @leaving_stat ~r/\b(leaving|leaves|left)[^\S\n]+(it|him|her|them)[^\S\n]*(?:at[^\S\n]*)?(?:\*\*[^\S\n]*)?\x{1}/iu
  def stat_object_fixes, do: [regain_stat(), {@leaving_stat, "\\1 \\2 battered"}]

  # r10 E-3: «Vex is still at 2 HP and Lyra at 4, so the party…» lost only the
  # first figure. A clause that only reports PCs' HP goes whole, with its
  # «, so» link; the following word gets its capital back.
  @hp_report ~r/\b\p{Lu}[\p{L}'-]+\s+(?:is|remains|stays|sits|stands)\s+(?:(?:still|now|only|down)\s+)?(?:at|on)\s+\d{1,4}\s*(?:HP|hit points?)\b(?:(?:\s*,\s*|\s*,?\s+and\s+)\p{Lu}[\p{L}'-]+\s+(?:(?:is|remains)\s+)?(?:at|on)\s+\d{1,4}(?:\s*(?:HP|hit points?))?\b)*(?:\s*,\s*(?:so|and)\s+|\s*[.;]\s*)?(?<next>\p{Ll})?/u
  def hp_report, do: @hp_report

  # Preposition/possessive that introduced a stripped HP figure ("at 0 HP",
  # "with only my 4 hp", "to 3/15 HP"). Followed by the strip sentinel.
  @stat_lead_in ~r/[^\S\n]*\b(?:(?:now|still)\s+)?(?:at|to|with|on|of|for)\s+(?:(?:only|just|barely)\s+)?(?:(?:my|his|her|their|its|your|our|the)\s+)?(?:(?:last|remaining)\s+)?(?=\x{1})/iu
  def stat_lead_in, do: @stat_lead_in

  # "The orc is at 4/15 HP and remains in the fight": dropping the stat must
  # take the copula too, or it reads "The orc is and remains" (r6 audit).
  # Only when a verb of the same subject follows: r12 E #44 «The dummy stands
  # at 19 of 20 HP, and the steward notes…» became «The dummy the steward…».
  @stat_copula ~r/[^\S\n]*\b(?:is|was|stands|sits)\s+(?:now\s+)?(?:at|on|down\s+to)\s+(?:(?:only|just|barely)\s+)?\x{1}[^\S\n]*,?[^\S\n]*(?:and|but)\s+(?!(?:the|a|an|his|her|its|their|my|your|our|this|that|he|she|it|they|we|you|I)\b)(?=\p{Ll})/u
  def stat_copula, do: @stat_copula

  # A clause that only reports a stat goes whole. Trailing: «…tone, and the
  # dummy now stands at <figure>.» (r12 E #34). Leading: «The dummy stands at
  # <figure>, and the steward notes…» keeps «The steward notes…».
  @stat_clause_trailing ~r/,?[^\S\n]+(?:and|but)\s+(?:the\s+|its\s+|his\s+|her\s+)?[\p{L}'’ -]{1,40}?\s+(?:(?:now|still|only)\s+)?(?:is|stands|sits|remains|stays)\s+(?:(?:now|still|only|down)\s+)?(?:at|on|to)\s+\x{1}(?=[^\S\n]*(?:[.!?…]|$))/u
  @stat_clause_leading ~r/(?<=^|[.!?…]\s)(?:The\s+|Its\s+|His\s+|Her\s+)?[\p{L}'’ -]{1,40}?\s+(?:(?:now|still|only)\s+)?(?:is|stands|sits|remains|stays)\s+(?:(?:now|still|only|down)\s+)?(?:at|on|to)\s+\x{1}[^\S\n]*,\s*(?:and|but)\s+(\p{Ll})/u
  def stat_clause_trailing, do: @stat_clause_trailing
  def stat_clause_leading, do: @stat_clause_leading

  @stat_trail ~r/(?<=\x{1})\s+(?:of\s+damage|damage)\b/iu
  def stat_trail, do: @stat_trail

  @tool_leak_words ~r/\b(?:attack|attacks|check|roll|damage|saving|save|initiative)\b/i
  def tool_leak_words, do: @tool_leak_words

  @recap_headers ~r/^\s*\*{0,2}\s*(?:(?:Combat|Battle)\s+(?:Status|State|Summary)|Current\s+(?:Status|Situation)|Status|Situation|Summary|Combat|Stats?|Battle)\s*\*{0,2}\s*[:：]\s*\*{0,2}\s*$/i
  @recap_row_hp ~r/\d{1,4}\s*\/\s*\d{1,4}\s*(?:hp|pg)/i
  @recap_row_ac ~r/\b(?:AC|CA)\s*\d+/i

  def recap_headers, do: @recap_headers
  def recap_row_hp, do: @recap_row_hp
  def recap_row_ac, do: @recap_row_ac

  @engine_meta [
    ~r/\bthe (?:system|engine|framework|backend)\s+(?:resolves|decides|processes|returns|handles)[^.]*\./i,
    ~r/\bthe (?:tool|function)\s+(?:resolves|returns|processes)[^.]*\./i,
    ~r/\bthe scene (?:resets|is reset)[^.]*\./i,
    ~r/\bI(?:'ll|’ll| will)? materiali[sz]e (?:it|this)(?:\s+in the world)?[^.]*\./i,
    ~r/\b(?:so (?:that )?it(?:'s|’s| is) (?:official|recorded|on record)|for the record|to make it official)[^.]*\./i,
    ~r/(?:\bI,?\s+)?\bas (?:the )?DM\b[^.]*\./i,
    ~r/\bthe success of the (?:check|study|examination|roll)[^.]*\./i,
    # The engine's own turn cue ("It's YOUR turn (DM)") echoed back as prose.
    ~r/[^.!?]*\bturno?\s*\(\s*DM\s*\)[^.!?]*[.!?]*\s*/iu,
    # Action-economy bookkeeping and engine/DM authority are interface, not
    # fiction (r2 audit: "Her action for this turn is spent", "the engine has
    # held the turn").
    ~r/[^.!?"“”]*\b(?:his|her|their|your|my) (?:action|bonus action|reaction)(?: for (?:this|the) turn)? (?:is|was|has been|had been) (?:already )?(?:spent|used up|used)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bthe engine (?:has |had )?(?:held|holds|keeps|kept|registers|registered|applies|applied|rejects|rejected|blocks|blocked)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:until|for|once) the DM (?:says|decides|resolves|narrates|confirms)\b[^.!?]*[.!?]+\s*/iu,
    # r4 audit: receipts and tool bookkeeping narrated back ("Lyra's inventory
    # is unchanged", "No tool was needed this beat", "The scene has been
    # updated…", "has already used her action", "not registered in the scene").
    ~r/[^.!?"“”]*\b(?:has|had) (?:already )?(?:used|spent) (?:his|her|their|my|your|its) (?:action|bonus action|reaction)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:inventory|belongings|gear|pack(?: and (?:purse|pouch))?) (?:is|are|stays?|remains?) (?:unchanged|untouched|as (?:it|they) (?:was|were))\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:no|the|a|this|that) tool (?:was|is|call|needed|required)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bthe scene (?:has been|was|is now|is) updated\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:not|never) (?:yet )?(?:registered|recorded) in the (?:scene|world|state)\b[^.!?]*[.!?]+\s*/iu,
    # "Lyra's Arcana check succeeds: she recalls…" keeps what follows the colon.
    ~r/(?<=^|[.!?]\s)[^.!?:"“”]*\bcheck (?:succeeds|fails|passes|is a success|is a failure)\s*(?:[:—–]|,(?:\s*(?:and|so)\b)?)\s*/iu,
    # r6 audit: "the engine won't allow another enemy", "pending confirmation".
    ~r/[^.!?"“”]*\bthe engine (?:won't|won’t|will not|doesn't|doesn’t|does not|can't|can’t|cannot|can|could|would|lets|allows|permits|has no)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:(?:pending|awaiting) (?:confirmation|resolution)|(?:is|remains) still pending|is pending)\b[^.!?]*[.!?]+\s*/iu,
    # r8 audit: tool receipts narrated back ("Aldric's account is recorded",
    # "Nothing has been handed over yet", "Her last spell slot is spent",
    # "Her Medicine check holds").
    ~r/[^.!?"“”]*\b(?:account|statement|testimony|version)\b[^.!?"“”]*\b(?:is|was|has been|stands) (?:now )?(?:recorded|noted|logged|on record)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bnothing (?:has (?:yet )?been|was) (?:yet )?(?:handed over|passed over|given|transferred)\b[^.!?]*[.!?]+\s*/iu,
    ~r/(?:^|(?<=[.!?]\s))[^.!?:"“”]*\b(?:answers|replies|responds|says|speaks)\b[^.!?:"“”]*\bin (?:English|Spanish|Castilian)\s*[:,]\s*/iu,
    ~r/[^.!?"“”]*\bspell slots? (?:is|are|was|were|has been|have been) (?:now )?(?:spent|used|gone|expended)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:check|save|saving throw|roll) (?:holds|stands)\b[^.!?]*[.!?]+\s*/iu,
    # r10: "Lyra has one first-level slot left", "the party must decide",
    # "Vex's account … is already on record".
    ~r/[^.!?"“”]*\bslots? (?:left|remaining)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:the party|you all|the group) must decide\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:already|still|now) on record\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:the )?combat (?:is|has) (?:now )?(?:over|ended|open|begun|underway)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:cannot|can't|can’t) (?:attack|act) again\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bwill answer (?:your question|on (?:his|her|their) turn)\b[^.!?]*[.!?]+\s*/iu,
    # r10 F: a companion's answer summarised as "Answers Vex that/: …".
    ~r/^\s*(?i:answers|replies to|tells|explains to)\s+\p{Lu}[\p{L}-]*[^:.!?"“”]{0,40}?(?::\s*|\s+that\s+)/u,
    # r11: "Thane's action this turn has already been spent", "Her last
    # first-level slot is now spent", "Lyra is first to act", "The errand is
    # done", "no handover has taken place yet", "nothing in her possession
    # changes", "nothing has changed hands".
    ~r/[^.!?"“”]*\b\p{L}+(?:'s|’s) (?:action|bonus action|reaction)(?: (?:this|for this|for the) turn)? (?:is|was|has|had)(?: already)?(?: been)? (?:spent|used up|used)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bslots? (?:is|are|was|were|has been|have been) (?:now )?(?:spent|used|gone|expended)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bis (?:the )?first to act\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bthe (?:errand|job|task|quest) is (?:now )?(?:done|finished|complete|completed|over)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bno handover has (?:yet )?(?:taken place|happened)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bnothing in (?:her|his|their|your|my) (?:possession|inventory|pack) changes\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bnothing (?:has )?changed hands\b[^.!?]*[.!?]+\s*/iu,
    # r12: "leaving her with no first-level slots", "nothing changes in his
    # pack", "the errand … stays closed", "still at full health", "have not
    # been registered", "her remaining slot is now her only one".
    ~r/\s*,?\s*leaving (?:her|him|them|me|you) with no (?:[\w-]+-level |spell )?(?:spell )?slots?(?: left)?\b/iu,
    ~r/[^.!?"“”]*\bnothing changes in (?:his|her|their|your|my) (?:pack|inventory|possession|belongings)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:errand|job|task)\b[^.!?"“”]{0,40}\b(?:stays|remains|is) (?:now )?closed\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:is|remains|stays) (?:still )?at full (?:health|hit points)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:has|have) not (?:yet )?been registered\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bslot is (?:now )?(?:her|his|their|my|your) (?:only|last) one\b[^.!?]*[.!?]+\s*/iu,
    # r13: "for the DM to reveal", "revealed on the DM's turn", "Vex's
    # declaration … is noted", "Vex's Stealth check succeeded, so…", "it has
    # not yet changed hands", "Mira's errand is complete", "No new effects
    # were applied this beat", "no combat sheet in the arena's records",
    # "scenery and not targets", "19 arrows left in his quiver".
    ~r/[^.!?"“”]*\b(?:declaration|intention|request|plan)\b[^.!?"“”]*\b(?:is|was|has been|stands) (?:now )?(?:noted|recorded|logged|registered)\b[^.!?]*[.!?]+\s*/iu,
    ~r/(?<=^|[.!?]\s)[^.!?:"“”]*\b(?:check|save|roll) (?:succeeded|failed|passed)\s*(?:[:—–]|,(?:\s*(?:and|so)\b)?)\s*/iu,
    ~r/[^.!?"“”]*\b(?:has not|hasn't|hasn’t) (?:yet )?changed hands\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b\p{L}+(?:'s|’s) (?:errand|job|task|quest) is (?:now )?(?:done|finished|complete|completed|over)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:this|that|the last) beat\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\beffects? (?:were|was|have been|has been|are) (?:now )?applied\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:combat|character|stat) sheets?\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bnot (?:valid )?targets\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b\d+ (?:arrows|bolts|darts|stones|sling stones) (?:left|remaining)\b[^.!?]*[.!?]+\s*/iu,
    # r14: death-save tallies ("one failure marked, two more to go", "two
    # successes and two failures", "with a roll of 12, marking one success…
    # cannot act this turn", "so no roll is needed"), "the errand for Mira's
    # ledger is complete", "has not been picked up yet", "registered practice
    # target", "will come on the next turn", "Thane is first to meet them".
    ~r/[^.!?"“”]*\b(?:one|two|three|a|no|\d) (?:more )?(?:success(?:es)?|failures?)(?: (?:now|still))? (?:marked|standing|recorded|logged|to go)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:one|two|three|no|\d) successe?s? and (?:one|two|three|no|\d) failures?\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:marking|marks) (?:one|a|two|three|\d|another) (?:success|failure)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bwith a roll of \d+\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bno (?:roll|save|check) is (?:needed|required)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:cannot|can't|can’t) act (?:this|on this) turn\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:errand|job|task|quest)\b[^.!?"“”]{0,40}\b(?:is|stays|remains) (?:now )?(?:done|finished|complete|completed|over|closed)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:has|have) not (?:yet )?been (?:picked up|taken|delivered|handed over)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:not (?:yet )?|now (?:a )?)registered (?:as )?(?:an? )?(?:practice )?(?:objects?|targets?|dummy|dummies)\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\b(?:on|in) the next turn\b[^.!?]*[.!?]+\s*/iu,
    ~r/[^.!?"“”]*\bis (?:the )?first to (?:meet|face|act|move|reach|strike|engage)\b[^.!?]*[.!?]+\s*/iu
  ]

  def engine_meta, do: @engine_meta

  # r13 D #17: «Two giant rats burst out… as the fight begins.» lost the rats
  # with the whole sentence and the beat came back empty twice (pause). The
  # bookkeeping clause goes first; the sentence-level patterns see the rest.
  @turn_meta_clauses [
    ~r/(?:^|(?<=[.!?]\s))\s*(?:the )?(?:combat|fight|battle|ambush|skirmish) (?:has )?(?:already )?(?:begun|begins|starts|started|breaks out|erupts)(?:\s+(?:in|at|on|by|across|inside)\s+[^.!?,;:"“”]{1,40})?\s*,\s*(?:and\s+)?(?=\p{L})/iu,
    ~r/,?\s+(?:just )?(?:as|and|when|while) (?:the )?(?:combat|fight|battle|ambush|skirmish|clash|melee) (?:has |now )?(?:begun|begins|starts|started|breaks out|erupts|is on)(?:\s+(?:in|at|on|by|across|inside)\s+[^.!?,;:"“”]{1,40})?(?=[.!?,;:])/iu,
    # r16 D #282 "…, but her arcana check fails and she finds nothing",
    # E #103 "Lyra's study of the circle succeeds: she reads…", E #43 "and
    # Lyra's slot for the spell is spent", D #271/#285 "and the errand stands
    # delivered", "so the errand ends here…", B #22 "and waits to see whether
    # the group wants her to…".
    ~r/\s*\b(?:but\s+)?(?:his|her|their|\p{L}+(?:'s|’s))\s+(?:\p{L}+\s+)?(?:check|roll|save)\s+(?:fails|failed|succeeds|succeeded|passes|passed)(?:\s+and\b|(?=[.!?,;:]))/iu,
    ~r/(?:^|(?<=[.!?]\s))\s*\p{L}+(?:'s|’s) (?:careful |quick |close |slow )?(?:study|search|look|examination|inspection|check|reading|scan)(?: (?:of|over|across) [^.!?:,;"“”]{1,60})? (?:succeeds|fails|pays off)\s*[:,;]\s*(?:and\s+)?(?=\p{L})/iu,
    ~r/,?\s*(?:and\s+)?\p{L}+(?:'s|’s) (?:\p{L}+\s+)?(?:spell )?slot (?:for the spell )?is (?:now )?(?:spent|used|gone|expended)(?=[.!?])/iu,
    ~r/,?\s*(?:and|so)\s+the (?:errand|job|task|quest) (?:is|stays|stands|remains|ends)\s+(?:now\s+)?(?:done|complete|closed|delivered|fulfilled|here)\b[^.!?"“”]*(?=[.!?])/iu,
    ~r/,?\s*(?:and\s+)?waits? to see (?:whether|if) (?:the (?:group|party|others)|(?-i:\p{Lu})\p{L}+) wants?\b[^.!?"“”]*(?=[.!?])/iu
  ]

  def turn_meta_clauses, do: @turn_meta_clauses

  # Turn order, whose decision it is and combat bookkeeping are the table's
  # interface, not the fiction: the initiative tracker already shows them.
  # Only for narration by a table actor: engine notes name turns on purpose.
  @turn_meta [
    # r13: the table has no DM in its fiction («aguarda la respuesta del DM»,
    # "for the DM to reveal"). Engine notes name the DM on purpose.
    ~r/(?<![«"“])[^.!?"“”]*\b(?-i:DM)\b[^.!?]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\b(?:it(?:'s|’s| is) (?:now )?[\p{L} ]+?(?:'s|’s) turn|the turn (?:now )?(?:passes|goes) to|(?:it(?:'s|’s| is) )?your turn\b|you have the first move|on (?:their|his|her|your) (?:own )?turn|when (?:they|he|she) declares? it)[^.!?]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\b(?:the (?:decision|choice) (?:is|remains|stays) (?:yours|theirs|in your hands|in [\p{L} ]+?(?:'s|’s) hands)|it(?:'s|’s| is) (?:up to you|your call))[^.!?]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\b(?:on \p{L}+(?:'s|’s) turn|the next move (?:is|belongs to)|\p{L}+(?:'s|’s) turn (?:is )?(?:closed|over|ends|done))[^.!?]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\b(?:(?:the )?(?:combat|fight|battle|ambush|skirmish) (?:has )?(?:begun|begins|starts|started|ended|ends|is over)|rolls? (?:for )?initiative)[^.!?]*[.!?]+\s*/iu,
    # r15 B #14/#217/#229/#233, D #93/#160, E #63/#88: receipts and tallies.
    ~r/(?<![«"“])[^.!?"“”]*\b(?:down to|at|with) (?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty) (?:of|out of) (?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty)(?: hit points| HP)?\b[^.!?]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\b(?:waits?|waiting) for the (?:group|party|others) to decide\b[^.!?]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\b(?:(?:the )?engine(?:'s|’s) (?:records?|ledger|state|sheet)|(?:in|from|by) the (?:game )?engine\b|stays? registered|until it is picked up|failed (?:stealth|check|roll|save) means)\b[^.!?]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\bis now in (?-i:\p{Lu})\p{L}+(?:'s|’s) possession\b[^.!?]*[.!?]+\s*/iu,
    # r16 E #12 "No roll or creature has been summoned yet", D #217 "his
    # question to Mira … waits for her answer", E #61 "is still waiting on
    # the steward's answer", D "The errand stands delivered."
    ~r/(?<![«"“])[^.!?"“”]*\bno roll\b[^.!?"“”]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\b(?:question|request)\b[^.!?"“”]{0,60}\b(?:waits?|is (?:still )?waiting) (?:for|on)\b[^.!?"“”]{0,40}\banswer\b[^.!?"“”]*[.!?]+\s*/iu,
    ~r/(?<![«"“])[^.!?"“”]*\bthe (?:errand|job|task|quest) (?:stays|stands|remains|ends)\s+(?:now\s+)?(?:done|complete|closed|delivered|fulfilled|here)\b[^.!?"“”]*[.!?]+\s*/iu,
    # r8 audit: "Initiative is set, and the clash begins", "Vex won initiative".
    ~r/(?<![«"“])[^.!?"“”]*\b(?:initiative (?:is|has been) (?:set|rolled|settled|decided)|(?:has |have )?won (?:the )?initiative|(?:acts|goes|decides) first|the first chance to act|(?:has|gets|takes) the first (?:move|turn|action)|turn is still open)\b[^.!?]*[.!?]+\s*/iu
  ]

  def turn_meta, do: @turn_meta

  @narrated_tool_brackets ~r/\[(?:establish(?:ing)? )?(?:fact|spawn|invocation|narration|action)\s*[:=][^\]]*\]/i
  def narrated_tool_brackets, do: @narrated_tool_brackets

  # ------------------------------------------------------------- puppeting

  # Proactive predicates of a PC (third person, plus bare forms used after
  # "you all"/"we" elsewhere). Entries are regex sources; passive states
  # ("is wounded", "falls", "stays", "remains", "stands") are deliberately
  # absent. "takes" excludes the engine's "takes 5 damage"/"takes a hit".
  @puppet_verbs [
    "attacks",
    "strikes",
    "hits",
    "swings",
    "casts",
    "conjures",
    "shoots",
    "fires",
    "draws",
    "unsheathes",
    "aims",
    "nocks",
    "readies",
    "prepares",
    "charges",
    "leaps",
    "jumps",
    "runs",
    "chases",
    "pursues",
    "lunges",
    "rushes",
    "summons",
    "invokes",
    "advances",
    "crosses",
    "climbs",
    "descends",
    "enters",
    "leaves",
    "exits",
    "steps",
    "moves",
    "opens",
    "closes",
    "pushes",
    "pulls",
    "grabs",
    "seizes",
    "takes(?!\\s+(?:\\d|damage|a\\s+(?:hit|blow|wound)|the\\s+(?:hit|blow)))",
    "picks",
    "drops",
    "turns",
    "examines",
    "inspects",
    "searches",
    "studies",
    "says",
    "speaks",
    "talks",
    "nods",
    "shouts",
    "yells",
    "whispers",
    "asks",
    "replies",
    "answers",
    "responds",
    "exclaims",
    "retorts",
    "decides",
    "agrees",
    "accepts",
    "approaches",
    "walks",
    "heads",
    "kneels",
    "crouches",
    "stands\\s+up",
    "gets\\s+up"
  ]

  # Gestures matched as the PC's immediate predicate, as in Spanish.
  @puppet_direct "(?:raises|lifts|tunes|comments|remarks|leafs|flips|gathers|(?:keeps|continues)\\s+(?:leafing|flipping|reading))"

  @puppet_adverb "(?:(?:already|then|also|just|now|simply|finally|suddenly|immediately|\\p{L}{3,}ly)\\s+)?"

  @puppet_qualified_action "#{@puppet_adverb}(?:(?:#{Enum.join(@puppet_verbs, "|")})|#{@puppet_direct})"

  def puppet_qualified_action, do: @puppet_qualified_action
  @doc "A subject pronoun: the verb after it is that subject's, not an inverted attribution."
  def subject_pronouns, do: ~r/^(?:she|he|they|i|we|you)$/iu

  def relative_pronoun, do: "(?:who|which)"
  def subordinators, do: "(?:when|while|as)"

  @pc_environment_tail ~r/,\s+and\s+(?=(?:the|a|an)\s+(?:air|light|heat|warmth|cold|breeze|wind|rain|fire|bird|jay|oak|door|window|room|hall|table)\b)/iu
  def pc_environment_tail, do: @pc_environment_tail

  @plural_moves "(?:cross|advance|set\\s+(?:off|out)|depart|leave|enter|decide|agree|accept|walk|head|approach|venture|move\\s+on|follow)"

  @collective_patterns [
    ~r/^\s*(?:—\s*)?(?:the group|the party|the team|the company)\s+(?:already\s+)?(?:crosses|advances|sets\s+(?:off|out)|departs|leaves|enters|decides|agrees|accepts|walks|heads|approaches|ventures|moves\s+on)\b/iu,
    ~r/^\s*(?:—\s*)?(?:the adventurers|the heroes|the companions)\s+(?:already\s+)?#{@plural_moves}\b/iu,
    ~r/^\s*(?:—\s*)?(?:you\s+(?:all|both|two)|all\s+of\s+you|both\s+of\s+you|the\s+(?:two|three|four|five|six)\s+of\s+you)\s+(?:already\s+)?(?:#{@plural_moves}|attack|charge|draw|nod)\b/iu,
    ~r/^\s*(?:—\s*)?you\s+(?:already\s+)?(?:decide\s+to|agree\s+(?:to|on)|choose\s+to|accept\s+the)\b/iu,
    ~r/^\s*(?:—\s*)?we(?:\s+all)?\s+(?:already\s+)?#{@plural_moves}\b/iu,
    ~r/^\s*(?:—\s*)?the\s+decision\s+(?:is|was|has(?:\s+already)?\s+been)\s+(?:already\s+)?(?:made|taken)\s+(?:between|among)\s+(?:you|all\s+of\s+you)\b/iu
  ]

  def collective_patterns, do: @collective_patterns

  def collective_heads,
    do: [
      "the group",
      "the party",
      "the team",
      "the company",
      "the decision",
      "the adventurers",
      "the heroes",
      "the companions",
      "you",
      "all of you",
      "both of you",
      "we",
      "as",
      "when",
      "once"
    ]

  @implicit_party_movement ~r/\b(?:as|when|once)\s+(?:you|we)(?:\s+(?:all|both))?\s+(?:approach|near|draw\s+(?:near|closer)|get\s+closer|head|venture|move\s+away|step\s+(?:away|aside)|walk\s+away|pull\s+away|leave)\b(?:(?:\s+(?:to|toward|towards|into|in|inside|out\s+of|away\s+from|from|through|up\s+to|closer\s+to|near|the|a|an)\b[^,;.!?…:«»“"\n]{0,120})?(?:,|(?=[;.!?…:«»“"\n]|$)))?\s*/iu
  @implicit_party_gesture ~r/(?:,\s*)?(?:\band\s+)?\b(?:(?:you|we)\s+(?:all\s+|both\s+)?(?:exchange|trade)\s+(?:a\s+)?(?:glances?|looks?)|(?:you|we)\s+(?:all\s+|both\s+)?look\s+at\s+each\s+other)\b(?:\s+(?:for\s+a\s+moment|for\s+a\s+few\s+seconds|in\s+silence|among\s+yourselves))?/iu
  @implicit_party_plan ~r/\b(?:if|could|can|may|might|propose|suggest|perhaps|maybe|let's|let’s|let\s+us)\b/iu
  @implicit_lead ~r/^\s*(?:as|when|once)\s+/iu
  @trailing_conj ~r/\s+(?:and|but|while|when|then)\s*$/iu

  def implicit_party_movement, do: @implicit_party_movement
  def implicit_party_gesture, do: @implicit_party_gesture
  def implicit_party_plan, do: @implicit_party_plan
  def implicit_lead, do: @implicit_lead
  def trailing_conj, do: @trailing_conj

  @speech_verbs "(?:says|asks|replies|answers|adds|retorts|exclaims|whispers|shouts|murmurs|mutters|comments|remarks)"
  @speech_attribution ~r/^\s*[,—-]?\s*#{@speech_verbs}\s+/iu
  # A pronoun ("…," she says) names nobody: it behaves like an implicit
  # attribution and keeps the previous speaker.
  @speech_attribution_name_first ~r/^(?>\s*[,—-]?\s*)(?!(?:he|she|they|it|I|we|you)\b)(\p{L}.{0,59}?)\s+#{@speech_verbs}\b/iu

  def speech_attribution, do: @speech_attribution
  @doc "Name-first attribution after a quote (`\"…,\" Lyra says`); group 1 is the speaker."
  def speech_attribution_name_first, do: @speech_attribution_name_first

  # ------------------------------------------------------ PC world leaks

  @time_skips [
    ~r/\b(?:half an hour|an hour|a while|a few minutes|a few hours|several days|a couple of hours|some time)\s+later\b/iu,
    ~r/\b(?:hours?|days?|minutes?)\s+later\b/iu,
    ~r/\bafter\s+(?:a while|an hour|a few hours|a few minutes|several hours)\b/iu,
    ~r/\b(?:the\s+)?(?:next|following)\s+(?:day|morning|dawn|evening|night)\b/iu
  ]

  def time_skips, do: @time_skips

  @npc_verbs "(?:says|replies|asks|exclaims|retorts|growls|adds|continues|shouts|shouting|whispers|answers|mutters)"
  @roles "(?:innkeeper|barkeep|barkeeper|bartender|tavernkeeper|steward|hooded\\s+figure|emissary|elder|old\\s+(?:man|woman)|dwarf)"

  @npc_speech_verbs ~r/\b(?:says|replies|asks|exclaims|retorts|growls|adds|continues|shouts|shouting|whispers|shrieks|curses|answers|mutters|murmurs)\b/iu
  # Verb-first ("says the innkeeper") and subject-first ("the innkeeper
  # says"); group 1 is the speaker in both.
  @npc_attributions [
    ~r/\b#{@npc_verbs}\s+the\s+(\w+)/iu,
    ~r/\bthe\s+(\w+)\s+#{@npc_verbs}\b/iu
  ]
  @npc_role_name ~r/^(?:innkeeper|barkeep|barkeeper|bartender|tavernkeeper|steward|hooded|emissary|elder|old|dwarf|guard|merchant|stranger|witness)\b/iu
  # "answers Lyra in a low voice:" / "asks Vex whether…" address Lyra/Vex;
  # only a bare inverted attribution ("…," says Mira) names the speaker.
  @npc_named ~r/\b#{@npc_verbs}\s+(\p{Lu}[\p{L}\p{M}]++)(?!\s*(?::|\b(?:in|that|whether|if|about|why|how|what|where|when|with|quietly|softly|calmly|gently|without)\b))/u
  @npc_name_speaks ~r/\b(\p{Lu}[\p{L}\p{M}]+)\s+(?:says|replies|asks|exclaims|retorts|growls|adds|continues|lowers\s+(?:his|her|their)\s+voice|shouts|shouting|whispers|curses|answers)\s*:/u
  @npc_voice_colon ~r/\b(?:lowers\s+(?:his|her|their)\s+voice|says\s+in\s+a\s+\w+\s+voice|answers|replies\s+in\s+a\s+\w+\s+voice|shouts|shouting|shrieks|howls|curses|whispers|bellows)\s*:/iu
  @npc_role_speaks ~r/(?:^|[,;:]\s*|\b(?:and|but|while|when)\s+)the\s+#{@roles}\b.{0,120}[—«"“]/iu
  @npc_role_relative_speaks ~r/\b(?:the|to\s+the|of\s+the)\s+#{@roles}\b(?<relative>\s*,?\s+who\s+(?:says|replies|asks|exclaims|retorts|growls|adds|continues|shouts|whispers|shrieks|curses|answers|tells)\b)/iu
  @own_speech ~r/\bI\s+(?:ask|say|reply|answer|exclaim|add|retort|tell|whisper|call\s+out)\b/iu

  def npc_speech_verbs, do: @npc_speech_verbs
  def npc_attributions, do: @npc_attributions
  def npc_role_name, do: @npc_role_name
  def npc_named, do: @npc_named
  def npc_name_speaks, do: @npc_name_speaks
  def npc_voice_colon, do: @npc_voice_colon
  def npc_role_speaks, do: @npc_role_speaks
  def npc_role_relative_speaks, do: @npc_role_relative_speaks
  def own_speech, do: @own_speech

  @solo_exec ~r/\b(?:(?:she|he|they|I)\s+)?(?:slides?\s+(?:a|her|his|my|their)\s+(?:finger)?nail|breaks?\s+(?:the|a)\s+(?:wax|seal|scroll|parchment)|unrolls?\s+the\s+(?:scroll|parchment)|picks?\s+up\s+the|grabs?\s+the|takes?\s+the\s+quill|casts?\s+an?\s+(?!glow|shadow|light)|fires?\s+an?\b|shoots?\s+an?\b|walks?\s+(?:toward|towards)|(?<!his\s)(?<!her\s)(?<!its\s)(?<!the\s)(?<!their\s)(?<!my\s)(?<!your\s)heads?\s+(?:off|out|toward|towards)|disappears?\s+into|reads?\s+(?:it\s+)?aloud|an\s+hour(?:'s|’s)\s+walk)/iu
  def solo_exec, do: @solo_exec

  # --------------------------------------------------- addressing a PC

  @question_cues [
    ~r/\bbefore you\b/iu,
    ~r/\bfor you\b/iu,
    ~r/\bwhat (?:do|will|would) you do\b/iu,
    ~r/\bif you (?:want|wish|like)\b/iu,
    ~r/\byour (?:turn|decision|call)\b/iu,
    ~r/\bup to you\b/iu
  ]

  def question_cues, do: @question_cues

  @doc "Without `¿` there is no open question to look back into."
  def name_in_open_question, do: ~r/\A(?!)/u

  def and_alt, do: "and"

  @doc "Unused in English (no opening mark); the vocative is parsed by name."
  def vocative_question, do: nil

  @interrogative "(?:what|which|who|whom|whose|where|when|why|how|is|are|was|were|do|does|did|have|has|had|can|could|will|would|should|may|might|shall)\\b"
  @prepositional_information "(?:in|on|at|from|with|about|to|for|by|of|into|toward|towards|under|over|after|before)\\s+(?:what|which|who|whom|whose|where|when|how\\s+(?:many|much))"

  @pc_question_information ~r/^(?:(?:and|so)\s+)?(?:what|which|who|whom|whose|where|how|when|why|#{@prepositional_information}|do\s+you\s+(?:remember|recall|know)|did\s+you\s+(?:see|hear|notice)|have\s+you\s+(?:seen|heard))\b/iu
  @pc_speech_wait ~r/^(?:(?:I\s+)?wait(?:\s+(?:here|there|by\s+the\s+bar|at\s+the\s+door))?(?:\s+for\s+(?:your\s+(?:answers?|replies|reply)|the\s+answers?|their\s+answers?))?(?:\s+before\s+deciding(?:\s+what\s+to\s+do)?)?)?\.?$/iu

  def pc_question_information, do: @pc_question_information
  def pc_speech_wait, do: @pc_speech_wait

  @question_run ~r/^((?:[^?.!¿\n]+\?\s*){1,3})(.*)$/su
  @question_item ~r/[^?.!\s][^?.!]*\?/u
  @question_body ~r/^(?:[^?.!]+\?\s*){1,3}$/u
  @vocative_joiner ~r/^(?:,\s*(?:and\s+)?|and\s+)(.+)$/iu

  def question_run, do: @question_run
  def question_item, do: @question_item
  def question_body, do: @question_body
  def vocative_joiner, do: @vocative_joiner

  # ------------------------------------------------- questions to an NPC

  @npc_roles Enum.join(
               ~w(innkeeper barkeeper barkeep bartender tavernkeeper steward emissary elder dwarf boy girl lad lass goatherd shepherdess shepherd miller blacksmith smith merchant trader guard ranger forester healer captain apprentice farmer fisherman priestess priest),
               "|"
             ) <> "|old\\s+(?:man|woman)|hooded\\s+(?:figure|man|woman)"
  @npc_qualifier ~S"(?:\s+(?:of|from|with)\s+(?:(?:the|a|an)\s+)?[\p{L}\p{M}][\p{L}\p{M}'’\-]{0,39})?"
  @npc_role "(?:#{@npc_roles})#{@npc_qualifier}"
  @spatial "(?:from\\s+[^\\n.!?:«»\"“”]{1,80}?,?\\s+)?"
  @open_quote "[«“\"'‘]?"
  @npc_address ~r/^#{@spatial}I\s+ask\s+(?<recipient>the\s+#{@npc_role})\s*[:,]\s*$/iu
  @npc_question ~r/^#{@spatial}I\s+ask\s+(?<recipient>the\s+#{@npc_role})\s*[:,]\s*#{@open_quote}(?:before\s+[^\n,.!?]{1,40},\s*)?(?<question>#{@interrogative}[^?]*\?)/iu
  @npc_vocative_question ~r/^(?:[—–]\s*)?(?<recipient>(?:the\s+)?#{@npc_role})\s*,\s*(?<question>#{@interrogative}[^?]*\?)/iu
  @npc_proper_name "(?-i:(?!The\\b|I\\b)[\\p{Lu}][\\p{L}\\p{M}'’\\-]{2,39})"
  @npc_named_address ~r/^#{@spatial}I\s+ask\s+(?<recipient>#{@npc_proper_name})\s*[:,]\s*$/iu
  @npc_named_question ~r/^#{@spatial}I\s+ask\s+(?<recipient>#{@npc_proper_name})\s*[:,]\s*#{@open_quote}(?:before\s+[^\n,.!?]{1,40},\s*)?(?<question>#{@interrogative}[^?]*\?)/iu
  @npc_named_vocative_question ~r/^(?:[—–]\s*)?(?<recipient>#{@npc_proper_name})\s*,\s*(?<question>#{@interrogative}[^?]*\?)/iu

  def npc_address, do: @npc_address
  def npc_question, do: @npc_question
  def npc_vocative_question, do: @npc_vocative_question
  def npc_named_address, do: @npc_named_address
  def npc_named_question, do: @npc_named_question
  def npc_named_vocative_question, do: @npc_named_vocative_question

  @bare_role Regex.compile!("^(?:#{@npc_role})$", "iu")

  @doc "Normalized NPC recipient label: lowercase, roles with their article (`the innkeeper`)."
  def normalize_recipient(recipient) do
    recipient = recipient |> String.trim() |> String.downcase()
    if Regex.match?(@bare_role, recipient), do: "the " <> recipient, else: recipient
  end

  def leading_article, do: ~r/^the\s+/u

  @npc_speech_spatial ~r/^from\s+(?:the\s+(?:window|bar|door|doorway|table|threshold|courtyard|road|path)|here|there),?\s+/iu
  @npc_speech_information ~r/^(?:(?:and|so)\s+)?(?:what|which|who|whom|whose|where|how|when|why|#{@prepositional_information}|are\s+you|is\s+there|are\s+there|is\s+it|do\s+you\s+know\s+(?:if|whether)|did\s+you\s+(?:see|hear|notice)|have\s+you\s+(?:seen|heard)|were\s+you\s+referring|did\s+you\s+mean|did\s+you\s+get\s+to\s+(?:see|hear))\b/iu
  @npc_speech_wait ~r/^(?:(?:I\s+)?wait(?:\s+(?:here|there|by\s+the\s+bar|at\s+the\s+door))?(?:\s+for\s+(?:(?:his|her|their)\s+(?:answer|reply)|an\s+answer))?(?:\s+before\s+(?:asking|ordering))?|I\s+stay\s+(?:here|there|at\s+the\s+door|by\s+the\s+bar)(?:\s+and\s+wait\s+for\s+(?:his|her|their)\s+(?:answer|reply))?)?\.?$/iu
  @npc_quoted_double ~r/^(?<prefix>[^«»“”"]{1,160})(?<open>[«“"])(?<speech>[^«»“”"]{1,1800})(?<close>[»”"])(?<tail>.*)$/su
  # Single quotes double as apostrophes ("What's"): the closing quote must be
  # followed by whitespace or the end of the text.
  @npc_quoted_single ~r/^(?<prefix>[^«»“”"'‘’]{1,160})(?<open>['‘])(?<speech>[^«»“”"‘]{1,1800}?)(?<close>['’])(?<tail>(?=\s|$).*)$/su
  @npc_recall_preface ~r/^when\s+you\s+(?:said|were\s+saying|say|mentioned|told\s+(?:me|us)|claimed|commented)\s+[^\n,.!?]{1,100},\s*/iu

  def npc_speech_spatial, do: @npc_speech_spatial
  def npc_speech_information, do: @npc_speech_information
  def npc_speech_wait, do: @npc_speech_wait
  def npc_quoted_speech, do: [@npc_quoted_double, @npc_quoted_single]
  @doc "Recall preface opening the first question (`When you said X, …`)."
  def npc_recall_preface, do: @npc_recall_preface

  def quote_pairs,
    do: %{"«" => ["»"], "“" => ["”"], "\"" => ["\""], "'" => ["'", "’"], "‘" => ["’", "'"]}

  def npc_literal_prefix(role),
    do:
      "^I\\s+ask\\s+#{role}\\s*[:,]\\s*[«“\"'‘]?(?:before\\s+(?:I\\s+)?(?:leave|leaving|go|going),\\s*)?$"

  def listeners(names),
    do:
      "^(?:#{names})(?:\\s*(?:,|and)\\s*(?:#{names}))*\\s+(?:can|may)\\s+(?:listen|hear)(?:\\s+in)?[.;]\\s*"

  def question_tail_opener, do: ~r/^\s*[»”"'’]?\s*\.?\s*/u
end

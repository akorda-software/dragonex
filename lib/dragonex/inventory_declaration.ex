defmodule Dragonex.InventoryDeclaration do
  @moduledoc """
  Reconoce declaraciones de jugador que piden recoger o entregar un objeto
  («cojo el libro», «se lo doy a Mira», «aquí tienes tu libro»). Solo detecta
  la intención: el DM decide si el cambio ocurre y lo registra con
  `grant_item`/`remove_item`, o confirma que no cambia nada con
  `confirm_inventory_unchanged`.

  Una entrega temporal con retorno en el mismo episodio selecciona
  `:round_trip`: exige dos tramos atómicos o una negativa tipada, aunque el
  saldo final sea idéntico. No identifica el objeto ni decide si se presta.

  Es deliberadamente amplio: un falso positivo cuesta una llamada de
  confirmación; uno negativo deja el inventario desincronizado de la prosa.
  Gestos que no mueven objetos («le doy un tajo», «tomo aire», «guardo la
  espada») se excluyen.
  """

  # Armas y gestos: desenvainar/envainar o «dar un golpe» no cambia posesión.
  @es_weapons "(?:espada|daga|hacha|maza|arco|ballesta|lanza|cimitarra|estoque|bast[oó]n|martillo|arma|armas|hoja|escudo|cuchillo|pu[nñ]al|hoz|garrote|honda)"
  # Equipo propio que se saca o se guarda sin cambiar de manos.
  @es_gear "(?:varita|vara|orbe|foco|s[ií]mbolo|amuleto|grimorio|libro\\s+de\\s+conjuros|antorcha|linterna|cuerda|herramientas|ganz[uú]as|mapa|odre|yesquero|botiqu[ií]n|kit|vendas?|espejo|pedernal|tiza|pluma|tintero)"
  @es_gestures "(?:un|una)\\s+(?:(?:buen[oa]?|gran|peque[nñ][oa]|liger[oa]|fuerte|seco|seca|suave)\\s+)?(?:paso|pasos|golpe|tajo|corte|mandoble|estocada|patada|pu[nñ]etazo|grito|salto|vuelta|rodeo|respingo|empuj[oó]n|tir[oó]n|sorbo|trago|vistazo|pisot[oó]n|palmada|codazo|cabezazo|manotazo|abrazo|beso)"

  @es_exclusions [
    # Negaciones: «no avanzo ni recojo nada», «sin entregárselo».
    ~r/\b(?:no|ni|sin|nunca)\s+(?:(?:me|te|se|le|les|lo|la|los|las)\s+){0,2}(?:cojo|recojo|tomo|agarro|guardo|entrego|doy|devuelvo|llevo|saco|entreg[aá]rse\p{L}*|d[aá]rse\p{L}*)\b[^.,;:]*/iu,
    # «saco» sustantivo: «en un saco de harina», «me levanto del saco».
    ~r/\b(?:un|el|del|al|los|unos|ese|este|aquel|cada)\s+sacos?\b/iu,
    ~r/\b(?:doy|damos)\s+#{@es_gestures}/iu,
    ~r/\b(?:le|les)\s+(?:doy|damos)\s+(?:#{@es_gestures}|las\s+gracias|la\s+raz[oó]n|la\s+mano|la\s+espalda|un\s+abrazo)/iu,
    ~r/\b(?:doy|damos)\s+(?:las\s+gracias|la\s+vuelta|media\s+vuelta|la\s+orden|la\s+se[nñ]al|la\s+alarma)/iu,
    ~r/\bme\s+doy\s+cuenta/iu,
    ~r/\b(?:tomo|tomamos|cojo)\s+(?:aire|aliento|nota|posici[oó]n|asiento|la\s+palabra|carrerilla|impulso|una\s+decisi[oó]n)/iu,
    ~r/\b(?:levanto|alzo)\s+(?:la\s+)?(?:vista|mirada|mano|manos|cabeza|voz|ceja)/iu,
    ~r/\bguardo\s+silencio/iu,
    ~r/\b(?:saco|guardo|envaino|desenvaino|enfundo|desenfundo)\s+(?:mi|la|el)\s+#{@es_weapons}/iu,
    ~r/\b(?:saco|guardo)\s+(?:mis?|la|el|las|los)\s+#{@es_gear}/iu,
    # Lo que ya es suyo («saco mi espejo de bolsillo») y gestos con «llevar».
    ~r/\bsaco\s+(?:mis?|tus?|sus?|nuestr[oa]s?)\s+/iu,
    ~r/\bme\s+llevo\s+(?:la|las|una|un)\s+(?:manos?|dedos?|pu[nñ]o)\b/iu,
    # Sacar algo del propio equipo no es adquirirlo: «saco una antorcha de
    # mi mochila y la enciendo».
    ~r/\b(?:saco|cojo|tomo|agarro)\s+[^.!?;]{0,40}?\bde\s+(?:mi|su|nuestra|nuestro)s?\s+(?:propi[oa]\s+)?(?:mochila|bolsa|zurr[oó]n|alforja|morral|faltriquera|cintur[oó]n|cinto|carcaj|vaina|bolsillo|petate|equipo|macuto)\b/iu,
    # «Me agarro a la raíz» es sujetarse, no adquirir.
    ~r/\b(?:me|te|se|nos)\s+agarr\p{L}*\s+(?:a|de)\b/iu
  ]

  @es_pickup ~r/\b(?:cojo|recojo|tomo|agarro|atrapo|saco|guardo|recupero|me\s+(?:guardo|llevo)|(?:me\s+)?(?:lo|la|los|las)\s+(?:cojo|recojo|tomo|agarro|guardo|llevo)|meto\s+[^.!?]{0,50}\ben\s+(?:la\s+|mi\s+)?(?:mochila|bolsa|zurr[oó]n|alforja|morral|faltriquera))\b/iu

  @es_delivery ~r/\b(?:entrego|le\s+entrego|se\s+(?:lo|la|los|las)\s+(?:doy|entrego|paso|devuelvo|tiendo|dejo)|(?:le|les)\s+(?:doy|paso|tiendo|devuelvo|dejo)|devuelvo|aqu[ií]\s+(?:tienes|ten[eé]is)|tom[ae]d?\s*[,:]|ten\s*[,:]|dejo\s+(?:el|la|los|las|mis?|sus?)\s+\p{L}+[^.!?;]{0,40}?\s+(?:sobre|en|junto)\b)/iu

  @en_weapons "(?:sword|dagger|axe|mace|bow|crossbow|spear|scimitar|rapier|staff|hammer|weapon|blade|shield)"

  @en_gear "(?:wand|rod|orb|focus|holy\\s+symbol|amulet|spellbook|torch|lantern|rope|tools|lockpicks|map|waterskin|tinderbox)"

  @en_exclusions [
    # Negations: "we're not here to take the book", "I won't keep it",
    # "without grabbing anything".
    ~r/\b(?:not|never|don't|won't|wouldn't|doesn't|didn't|can't|without|nor|no\s+need\s+to)\s+(?:\p{L}+\s+){0,3}?(?:take|taking|grab|grabbing|pick|picking|keep|keeping|pocket|pocketing|give|giving|hand|handing)\b[^.,;:!?]*/iu,
    ~r/\b(?:as|how|what)\s+you\s+give\s+(?:it|them)\b/iu,
    ~r/\btake\s+(?:a\s+(?:deep\s+)?(?:breath|step|look|moment|seat|swing|stab)|cover|aim|position|note|charge|heart)/iu,
    # r6 tower/crypt: "take a closer look", "take a quick peek" paused the DM.
    ~r/\btake\s+(?:a|an|one|another)\s+(?:\p{L}+\s+){0,2}(?:breath|breaths|step|steps|look|peek|glance|moment|seat|knee|stance|turn|rest|break|sip|swig|bite|walk|stroll|swing|stab)\b/iu,
    # Drawing on one's own kit is not acquiring anything: "I take a torch
    # from my pack and light it".
    ~r/\btake\s+(?:out\s+)?(?:a|an|the|my|one|some|two|three)?\s*[^.!?;]{0,40}?\b(?:from|out\s+of|off)\s+(?:my|his|her|their|our)\s+(?:own\s+)?(?:pack|backpack|bag|pouch|satchel|belt|quiver|sheath|scabbard|kit|pocket|pockets|bandolier|haversack|sack)\b/iu,
    ~r/\bgive\s+(?:(?:him|her|them|it)\s+)?(?:a|an)\s+(?:nod|shout|look|smile|signal|push|shove|kick|wave|glance)/iu,
    ~r/\b(?:give|offer)\s+(?:my\s+)?thanks/iu,
    ~r/\b(?:draw|sheathe|stow|put\s+away|ready|raise)\s+(?:my|the)\s+#{@en_weapons}/iu,
    ~r/\b(?:draw|stow|put\s+away|ready|raise|take\s+out|pull\s+out)\s+(?:my|the)\s+#{@en_gear}/iu,
    ~r/\bkeep\s+(?:it|them|my\s+\p{L}+)\s+(?:ready|close|handy|raised|lit|low|steady)/iu,
    ~r/\bkeep\s+(?:watch|quiet|still|low|going|moving|an\s+eye)/iu,
    # Orders and postures, not possession: "keep your hands where I can see
    # them", "keep back", "keep calm" (r4 tower: a false pickup paused the DM).
    ~r/\bkeep\s+(?:your|his|her|their|our|my)\s+\p{L}+/iu,
    ~r/\bkeep\s+(?:the|that|this)\s+(?:door|gate|shutters?|windows?|hatch|fire|lantern|torch)\s+(?:barred|closed|shut|open|locked|lit|burning|guarded|covered)\b/iu,
    ~r/\bkeep\s+(?:those|these|the|that|this)\s+(?:hands?|arms?|eyes?|heads?|voices?|distance|mouths?|feet|backs?|guard|weapons?|blades?)\b/iu,
    ~r/\bkeep\s+(?:back|away|calm|close|together|down|up|out|behind|clear|alert|safe|talking|in\s+(?:mind|sight|line))\b/iu,
    # r6: holding something in a state is not acquiring it ("keep the stairs
    # covered", "keep an arrow ready", "keep the pen poised over the line",
    # "keep it below us"), nor is "keep calling/watching".
    ~r/\bkeep(?:s|ing)?\s+\p{L}+ing\b/iu,
    ~r/\bkeep(?:s|ing)?\s+(?:the|that|this|those|these|an?|one|it|them)\s+(?:[^.!?;,]{0,40}?\s+)?(?:covered|ready|raised|lit|low|high|steady|closed|open|shut|barred|guarded|close|clear|safe|poised|hovering|aimed|trained|nocked|drawn|angled|planted|level|still|quiet|busy|at\s+bay|in\s+(?:sight|view|check|place|line)|on\s+(?:target|guard))\b/iu,
    # Pointing or holding something somewhere, with a short object so "keep
    # the sketch and mark the bend by the oak" stays a pickup.
    ~r/\bkeep(?:s|ing)?\s+(?:the|that|this|those|these|an?|one|it|them)\s+(?:\p{L}+\s+){0,2}?(?:on|over|toward|towards|between|against|near|under|behind|beside|below|above|away|back|off|down|up|out|in\s+(?:your|my|our|his|her|their)\s+sights|from\s+\p{L}+ing)\b/iu,
    ~r/\btake\s+(?:it|them|him|her|the\s+\p{L}+)\s+(?:by\s+surprise|down|out|on|apart|in\s+(?:stride|hand))\b/iu,
    ~r/\btake\s+(?:the|a|my|his|her|your|our|their)\s+(?:shot|lead|point|rear|flank|watch|first\s+watch|left|right|risk|chance|hint|blame|bait|job|offer|deal|oath|stairs|high\s+ground|initiative|plunge|hit)\b/iu,
    ~r/\btake\s+(?:the\s+)?(?:closer|closest|nearer|nearest|first|second|other|last|bigger|biggest|smaller|left|right)\s+one\b/iu,
    # r7: grips, places and orders, not acquisitions.
    ~r/\btake\s+hold\s+of\b/iu,
    ~r/\btake\s+(?:my|his|her|their|our|your)\s+(?:place|places|position|post|stand|turn|seat|time)\b/iu,
    ~r/\btake\s+(?:it|him|her|them)\s+(?:quietly|silently|alive|from\s+behind|first|while|now|together)\b/iu,
    ~r/\btake\s+point\b/iu,
    ~r/\btake\s+the\s+(?:front|back|middle|center|centre|van|point)\b/iu,
    ~r/\bgrab(?:s|bed|bing)?\s+(?:onto\s+)?(?:the|a)\s+(?:rail|railing|rope|ledge|ladder|edge|rung|branch|wall|door\s*frame|handle|reins|banister|lip|post)\b/iu,
    ~r/\b(?:my|his|her|their|your|a|the|its|one)\s+pockets?\b/iu,
    ~r/\b(?:a|one|my|his|her|their|your|the)\s+hand\s+(?:over|on|to|against|across|onto)\b/iu,
    ~r/\b(?:want|wants|wanted|like|let|lets|have|has)\s+(?:you|him|her|them)\s+(?:to\s+)?keep\b/iu,
    ~r/\bkeep(?:s|ing)?\s+(?:to|off|low|quiet|still|clear|close|watch|an?\s+(?:eye|ear|lookout))\b/iu,
    ~r/\bkeep(?:s|ing)?\s+(?:my|his|her|their|your|our|the|that|this)\s+\p{L}+\s+\p{L}+ed\b/iu,
    ~r/\btake\s+(?:a|an|one|two|three|four|some|a\s+few)\s+(?:riders?|men|man|soldiers?|guards?|scouts?|spearmen|archers?|volunteers?|sentr(?:y|ies))\b/iu,
    ~r/\b(?:before|until|once|when|if)\s+(?:I|we)\s+(?:hand|give)\b/iu
  ]

  @en_pickup ~r/\b(?:pick(?:s)?\s+(?:it\s+|them\s+)?up|take|grab|pocket|stash|stow|collect|retrieve|keep|put\s+[^.!?]{0,50}\b(?:in|into)\s+my\s+(?:pack|bag|backpack|pouch|satchel))\b/iu

  @en_delivery ~r/\b(?:hand(?:s)?\s+(?:it|them|over|the|her|him)|give\s+(?:it|them|her|him|the)|return\s+(?:it|them|the)|here\s+(?:you\s+(?:go|are)|it\s+is|is\s+your|'s\s+your)|here's\s+your)\b/iu

  # A temporary loan is an episode with two custody changes, even when the
  # final stock is identical. These bounded intent patterns select a stricter
  # receipt contract; they never extract quantities or decide that a loan occurs.
  @es_loan ~r/\b(?:prest(?:o|as?|amos|an|e|es)|(?:pido|tomo|cojo|recibo)\b[^.!?;]{0,80}\bprestad[oa]s?)\b/iu
  @es_temporary ~r/\b(?:un\s+(?:instante|momento|segundo)|brevemente|temporalmente|solo\s+para\s+(?:ver|mirar|examinar|inspeccionar))\b/iu
  @es_return ~r/\b(?:devuelvo|devuelve[ns]?|devolvemos|devolver[eé])\b/iu
  @es_immediate_return ~r/(?:\b(?:devuelvo|devuelve[ns]?|devolvemos|devolver[eé])\b[^.!?;]{0,100}\b(?:inmediatamente|enseguida|en\s+seguida|al\s+instante|acto\s+seguido)|\b(?:inmediatamente|enseguida|en\s+seguida|acto\s+seguido)\b[^.!?;]{0,60}\b(?:devuelvo|devuelve[ns]?|devolvemos|devolver[eé])\b)/iu
  @es_no_return ~r/\b(?:no|ni|sin|nunca)\s+(?:(?:me|te|se|le|les|lo|la|los|las)\s+){0,3}(?:devuelv\p{L}*|devolv\p{L}*)\b[^.,;:]*/iu
  @es_future_return ~r/\b(?:ma[nñ]ana|otro\s+d[ií]a|m[aá]s\s+tarde|la\s+semana\s+que\s+viene|despu[eé]s\s+de\s+la\s+aventura)\b/iu

  @en_loan ~r/\b(?:borrow|lend|lends|loan|loans)\b/iu
  @en_temporary ~r/\b(?:a\s+(?:moment|second)|briefly|temporarily|just\s+to\s+(?:look|see|examine|inspect))\b/iu
  @en_return ~r/\b(?:return(?:s)?|(?:give|gives|hand|hands|get|gets)\b[^.!?;]{0,60}\bback)\b/iu
  @en_immediate ~r/\b(?:immediately|straight\s+away|right\s+away|at\s+once)\b/iu
  @en_no_return ~r/\b(?:not|never|don't|doesn't|do\s+not|does\s+not|without)\s+(?:return\w*|giv\w*|hand\w*|get\w*)\b[^.,;:]*/iu
  @en_future_return ~r/\b(?:tomorrow|later|another\s+day|next\s+week|after\s+the\s+adventure)\b/iu

  @type kind :: :pickup | :delivery | :both | :round_trip

  @doc "`:pickup`, `:delivery`, `:both`, `:round_trip` o `nil` para la declaración."
  @spec kind(String.t() | nil, atom()) :: kind() | nil
  def kind(text, locale \\ :es)

  def kind(text, locale) when is_binary(text) do
    {exclusions, pickup, delivery} = patterns(locale)
    cleaned = Enum.reduce(exclusions, text, &Regex.replace(&1, &2, " "))

    if round_trip?(cleaned, locale) do
      :round_trip
    else
      ordinary_kind(cleaned, pickup, delivery)
    end
  end

  def kind(_, _), do: nil

  @doc "Classify pickups and handovers for checkpoints without a stored inventory requirement."
  def legacy_kind(text, locale \\ :es)

  def legacy_kind(text, locale) when is_binary(text) do
    {exclusions, pickup, delivery} = patterns(locale)
    cleaned = Enum.reduce(exclusions, text, &Regex.replace(&1, &2, " "))
    ordinary_kind(cleaned, pickup, delivery)
  end

  def legacy_kind(_, _), do: nil

  defp ordinary_kind(text, pickup, delivery) do
    case {Regex.match?(pickup, text), Regex.match?(delivery, text)} do
      {true, true} -> :both
      {true, false} -> :pickup
      {false, true} -> :delivery
      _ -> nil
    end
  end

  defp round_trip?(text, :en) do
    text = Regex.replace(@en_no_return, text, " ")

    (Regex.match?(@en_loan, text) or
       (Regex.match?(@en_pickup, text) and Regex.match?(@en_temporary, text))) and
      Regex.match?(@en_return, text) and
      (Regex.match?(@en_immediate, text) or Regex.match?(@en_temporary, text)) and
      not Regex.match?(@en_future_return, text)
  end

  defp round_trip?(text, _) do
    text = Regex.replace(@es_no_return, text, " ")

    (Regex.match?(@es_loan, text) or
       (Regex.match?(@es_pickup, text) and Regex.match?(@es_temporary, text))) and
      Regex.match?(@es_return, text) and
      (Regex.match?(@es_immediate_return, text) or Regex.match?(@es_temporary, text)) and
      not Regex.match?(@es_future_return, text)
  end

  defp patterns(:en), do: {@en_exclusions, @en_pickup, @en_delivery}
  defp patterns(_), do: {@es_exclusions, @es_pickup, @es_delivery}
end

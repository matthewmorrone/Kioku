import Foundation

// English words that can be spelled entirely in romaji syllables (made, take, shone), so
// SongNarrationRomaji leaves them to the English voice; any other word that spells cleanly as kana is
// romaji. Dictionary words that turn up in ordinary English prose, checked against the example
// sentences' English. A word that is far likelier Japanese here (sora, tori, ai, ni, wa) is left out even
// where an English dictionary has it, and Japanese words English has borrowed (kanji, karaoke) are in.
nonisolated enum EnglishKanaLookalikes {
    static let words: Set<String> = Set("""
        abandon abase abate aberration abide abode abomination aborigine abuse adage adagietto adagio adamantine
        adamite addition adenine adenoma adenosine adieu adipose ado adobe adoration adore aeon aerate aeration
        aerie aero affine afire again agami agape agate age agen agenda agio agitate agitation ago agonise agonize
        agora agouti agua ague aha aide aire akin amaze ameba amen amide amin amine amino amma amman ammo ammonia
        ammonite ammunition amoeba amoroso amuse an anaemia anaerobe anan anatase anchorage andante andantino
        andesite anemia anemone aneurin angina angioma anhedonia anima animate animation anime anion anise anisette
        annatto annona annotate annotation anoa anode anon antagonise antagonize ante antenna antennae anti antidote
        antigen antihero antipode antipope anyone apatite ape apogee aporia appanage apparition appassionato appease
        appendage appetite appoggiatura appointee apposition aragonite arapaima are area arena aria arietta arioso
        arise arisen aroma aromatisation aromatization arose arouse arrange arrearage arroyo asafetida ashore aside
        asinine assai assassin assassinate assassination assise assize assuage assume assure atchison ate
        atomisation atomise atomization atomize atone atta attain attention attenuation attire attitude audio
        audiotape audition augite auntie aura aurora aurorae auto automata automate automaton autosome awake awaken
        aware awoke awoken azide azotemia azure azurite babe babirusa baboon babu bade bagasse baggage baggie
        baguette bain bake ban banana banda bandage bandanna bane bani banjo banya banyan bare bari barite baritone
        baron barra barrage barramundi barren barrette barrio baru baryon base baseman basenji basin basso bassoon
        bataan bate bateman baton batten baya bayou bazooka be bean beanie beaten beatitude beau bee been before
        began begin begonia begotten beguine begun beige beira bemoan bene benjamin benn bennie bento bentonite
        benzene benzine benzoate benzofuran benzoin beriberi beside besiege beta betide beware bibi bidden bide bien
        bija bijou bike bikini bin bine binge bingo bio biome bioremediation biota biotin biotite biotope bison bite
        bitten bitumen bizarre boba bobbin bobo bode bodega boden bogan bogie bogo boho bonanza bonbon bondage bone
        bonfire bongo bonito bonobo bonsai bonze boo boogie boohoo bookie boon booze bora borage borate bore boron
        bose boson bosun bougie bozo bubo buffoon bufo bun bungee bunion bunsen bureau burette burin burrito
        butadiene butane butene butte button chafe chai chain chaise chaka change changin chanson chao chapati
        chapatti chapeau chaperon chaperone chapin charade chase chateau chayote chia chide chien chiffon chimaera
        chime chimera chin china chinaware chine chino chitin chiton chitosan choke choose chopin chore chorea
        chorine chorion chose chosen choya chun chute dada dade dado daemon dagoba damage danio danseuse dare data
        database date daze deaden deafen deaminase dean dearie debase debate debenture debutante dedifferentiation
        deepen defamation defame defense define definite definition defuse degenerate degeneration degu
        dehumanisation dehumanization demagogue demean dementia demi demimonde demise demitasse demon demonise
        demonize demote demotion demure den denaturation dengue denominate denomination denotation denote dense
        dentata dentin dentine dentition denture denudation deodorisation deodorization depose deposition depuration
        deride derision desensitisation desensitization desire detain detente detention deteriorate deterioration
        detonate detonation detune deuteron dewan diabase diamine dian diatessaron diatomite die diene dietitian
        differentiate differentiation diffuse diffusion digitise digitize dike dime dimension diminuendo diminution
        din dine dingo diode diorama diorite dire disabuse disaccharide disarrange disease disengage disorientation
        disseminate dissemination dissension dissipate dissipation dissuade dissuasion disuse ditto do dodo doe doge
        doggo doin domain dome dominate domination dominion domino don donate donation done donjon doon dopa
        dopamine dope dorado dosage dose dotage dote douse doze dozen dude due duke duma dune dungaree dungeon dunne
        dunno duo dupe dura duration durian ease eaten ebonite echo eddo edema edition eerie effeminate effete
        effuse effusion ego emanate emanation emendation emetine emirate emission emma emo emoji emotion emu
        endosome endure enema engage engine ennui ensue ensure entente entire entourage enumerate enumeration eon
        epidote episode epitome era erase erasure ere erika erode erosion erotomania errata erudite erudition etude
        eukaryote eureka euro ezine fade faerie fain fake fame famine fan fandango fanfare fantasia fare farina faro
        fashion fate fatigue fatten faze fazenda feature federation fedora fee feminine feminisation feminization
        ferri ferrite fete fide fife fifo figaro figure figurine fine finesse finite finitude fire firehouse fireman
        firemen fireside fisetin fission fissure foe fondue footage fora forage foramen fore forebode forego
        foregone foreman forenoon foresee foreseen foreshore fossa fosse foundation fountain fugue fuji fume
        fumigate fumigation fun fungi fungo furigana furore fuse fusee fusion futon future fuze gabion gaffe gaga
        gage gain game gamete gamma gammon gangue ganja gape garage gare garrison gate gateau gatehouse gauge gauze
        gaze gazebo gazette geese geisha geminate gemma gene genera generate generation genie genoese genome genre
        gentian genuine geode geta gettin gibbon gibe gimme gin giraffe giro go goanna goatee gobo goin gone gonna
        goo goon goose gore gotcha gotta gotten gouge gourami guan guanidine guanine guano guanosine guarana guarani
        guarantee guenon guide guinea guise gumma gun gunfire gunman gunmen gunna guru gutta ha habanera habitation
        habituation haiku hain hamate hanna happen harangue hare hasan hate haze he hee hegira hemangioma hematite
        hematoma hematuria heme hemin hemosiderin hen henbane henhouse henna heparin hepatoma here herein hereto
        heretofore heritage hero heroin heroine heron hesitate hesitation hetero heterotopia hi hidden hide hike
        hinge hippie hippo hiragana hire ho hobo hoe hogan homage home homemade homepage homesite homie homo
        homogenisation homogenization honcho honda hone hoodie hoodoo hoon hoopoe hope hopi horizon hosanna hose
        house housemate hubba hue huge human humane humanisation humanitarian humanization huron idea ideate
        ideation iguana image imagination imagine imago imide imitate imitation immature immediate immense
        immoderate immune immunisation immunization immunogen in inane inanimate inattention inaugurate inauguration
        indefinite indentation indenture indigo induration infatuation infinite infinitude info infuriate infuse
        infusion inhibition inhuman inhumane initiate initiation injure inmate inn innate innominate innuendo inro
        insane insemination insensate inshore inside insinuate insinuation insure intake intense intension intention
        interrogate interrogation intima intimate intimation intimidate intimidation into intonation intone
        intubation intuition inundate inundation iodide iodine iodo ion ionisation ionise ionization ionize iota
        irate irene iron ironman ironware irradiation irrigate irrigation irritate irritation isobutane
        isomerisation isomerization isotope issue itemisation itemise itemization itemize iterate iteration jabiru
        jade jadeite jake jami japan jingo jinn jiujitsu join jojoba joke josie juba judo jujitsu juju jujube juke
        june junta jure jute kabuki kahuna kakapo kamikaze kangaroo kanji kappa karaoke karate katakana kauri keen
        keita keno keratin keratinisation keratinization kerosene keto ketone kiddo kimono kinase kinda kinetochore
        kinkajou kino kite kitten kittiwake koine kookaburra korin koruna kudzu kunzite ma machination machine macho
        madame madden made maduro mafia magazine mage magenta magi maha maharaja mahone mahonia maidan maiden main
        maintain maise maisonette maize make mako mamma mammon mamo man mana manage manatee mandarin mandate mane
        manga manganese manganite mange mango mani mania manna mannan mannose mano mansion manta manteau mantissa
        mantua manuka manure maomao mapo mare maria marijuana marina marinade marinara marinate marine marionette
        maritime maroon marriage marron masha mashie mason massa massage masse masseuse mate matinee matte matti
        maturation mature maya mayo mayonnaise maze me mean meantime measure mechanisation mechanization media
        median mediate mediation meditate meditation mediterranean mega megaton mein meio meme memento memo
        memorisation memorise memorization memorize men menagerie menopause mensa mensuration mention menu mere
        meridian meringue mesa meson mesopotamia message messin messuage meta metadata metazoan meteorite mezzanine
        mezzo michigan midden mien mike mime mine mini miniature miniaturisation miniaturization minima minimisation
        minimise minimization minimize minion minnie mintage minute minuteman minutia minutiae mirage mire miro miso
        misshapen mission misuse mite mitigate mitigation mitten mizzen moan mocha mode moderate moderation moderato
        moha moho moire moissanite mojo mona monazite monetisation monetise monetization monetize mongoose monoamine
        monomania monosaccharide monotone monsoon montage montana montane monte moo moon moonrise moonshine moorage
        moose mope mora moraine more morin morion moron morose motion motorisation motorization motto mountain
        mountainside mouse mousse mouton moyo muezzin muffin mundane mungo murine murre muse musette mutagen mutate
        mutation mute mutton myoma myopia myosin myotonia nacho nada name namesake nana nankeen nano napa nape nappe
        naringin narrate narration natation nation nature nausea negate negation negotiate negotiation nematode neon
        nerine neuroma neuron neurone niagara nine nineteen ninja nipa no node noggin noise nome nominate nomination
        nominee non nonagon none nonhuman nonsense nonzero noon noontide noontime noose nope nose notation note
        notion noumenon noun nude nuke numeration numero nun nutation oaken obese oboe odeon oedema offense okapi
        okurigana omega omen omission on one onetime onion onomatopoeia onshore onside onto ooze open opera operate
        operation operetta opiate opine opinion oppose opposite opposition orange orangeade orangutan oration
        oratorio oreo oribi orientate orientation origami origin originate origination otto outage outta outtake
        ozone pa pachinko paean pagan page pagination pagoda paho pain pajama pan panama panda pandan pandora pane
        panorama pantomime papa papain paparazzi papaya pape para parachute parade paradise paraffin paragon
        paranoia parasite pare parentage pari pasha passage passe passerine passion passionate pataka pate paten
        patentee patina patio patisserie patten pause pea peahen pean pee peekaboo peerage pekan pekoe pen penguin
        penman pension pentagon pentane pentose pepino pepo pepperoni pereira peri peridotite perigee peruse peseta
        peso pete petite petition peyote pi pianissimo piano piazza pichi pie piezo pigeon pika pike pikeman pimento
        pimiento pin pina pinafore pine pinene pinion pinkie pinna pinnate pino pinta pintado pinto pipa pipe
        piperazine piperine pipette pippin piranha pirate pirogue pirouette pita piton pizza pizzeria poise poison
        poke pomade pomato pome poncho pongee pontoon poo poon pope poppa poppin pore pose position posse possession
        potage potato potion poundage pudenda puffin puja puke puku puma pun puna punta pupa pupation purana pure
        puree purine putamen rabbi rada radian radiate radiation radii radio radioisotope radioman radiosonde radome
        radon raffia raga rage rain raise raisin raja rake ramekin ramen rami ramie ran rana rancho randomisation
        randomization range rani rape rare rasa rata rate ratio ration rattan raya rayon raze re rearrange reason
        reassume reassure rebate rebuke redden redefine redefinition redo redone reese referee refine refuge refugee
        refuse refutation refute regain regatta regenerate regeneration reggae regia regime regimen regimentation
        region rein reina reissue reiterate reiteration rejoin remade remain remake remarriage remediation remission
        remora remote remuneration rename rendition renegade renege renegotiate renegotiation renin renumeration
        reopen reoperation reparation repetition repose reposition repudiation reputation repute rerun reseda
        reshape reside residue resin resonate resume retain retake retention retina retinue retire reunion reunite
        reuse ribbon ribose ridden ride rife rima rime rinse riparian ripe ripen rise risen rishi rita rite roan
        roanoke robe robin rode rodeo roe rogan rogue rohan romaine romaji romero ronde rondo ronin rookie roommate
        rope rosario rose roseate rosette rosin rota rotate rotation rote rotenone rotisserie rotten rotunda rouge
        rouse route routine routinisation routinization rowan rubato rude rue ruffian rugosa ruin ruination rumen
        ruminate rumination rummage run rune rupa rupee ruse russia rutabaga rutin sabina sabine sabotage saccharide
        saccharin saccharine sade safari safe saga sage sagitta sago saiga saimiri sake samara samaria same samurai
        sancho sane sanguine sanidine sanitation sarangi sari saron sashimi satan sateen satiation satin satire
        satirise satirize saturate saturation sauna sausage saute sea seaman seamen seashore seaside season sedan
        sedate sedation sedimentation sedition see seen seepage segue seine seise seize seizure semen semi seminoma
        semitone senate senna sensation sense sensitisation sensitization separate separation sepia seppuku sera
        serenade serenata serene serine serosa serotonin serra serrano serration sesame session seta seton settee
        sewage shade shake shaken shaman shame shan shape share shinbone shine shire shoe shoeshine shogun shogunate
        shone shoo shore shoreside shuba shun side siderite sidi siege sienna sierra simian sin sine sinfonia
        sinfonietta singe sinuate sion sire siren sise site situation size so soda sodden sofa soho soma
        somatisation somatization some someone sometime somite son sonata sonatina soon sore sorrento souse soutane
        sudden sue suede suite sukiyaki summarisation summarise summarization summarize summation summon sumo sun
        sundae sunken sunrise sunshade sunshine suntan superannuation superego supine suppose supposition
        suppuration sure surrogate sushi suture suzerain taboo taenia taffeta tagua taipan take taken takin tamanu
        tamara tamarin tan tanga tango tania tannin tapa tape tara tarragon tasse tatami tattoo taupe taurine tea
        teahouse teammate tease teatime tee teen teenage tekken ten tendon tenon tenpin tense tension tenure tepee
        teratoma teredo terrain terrapin terrazzo terrine terrorise terrorize tiara tibia tide tie tien tiffin tikka
        time timon tin tinamou tine tinea tinge tinware tipe tirade tire tiresome tisane tissue titanate titania
        titanite titian to toboggan toe toffee tofu toga toke token tomato tome ton tone tonga tongue tonkin tonnage
        tonne tonsure too toon tope topi tore toro tote toto toupee towage tsunami tuan tuatara tuba tube tuberose
        tuition tuna tune tureen tutti tutu unaware unbeaten unbutton underage underrate undine undo undone undue
        unease uneaten unforeseen unhuman uniate unio union unionisation unionization unison unitarian unite unmade
        unripe unsafe unsee unseen unshaken unsure untie unto upon uraninite urate urea urease uremia urinate
        urination urine usage use uteri uterine utopia utopian wade wadi wage wagon wahoo wake waken wan wane wanna
        wannabe wanton wapiti ware warehouse warehouseman warren wasabi wattage wawa woe woke woken woman womanise
        womanize women won woo wooden woohoo wore worrisome yahoo yoga yogi yoke yore you yuan yuppie zain zaman
        zebu zero zeta zine zoisite zonation zone zoo zorro zucchini
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}

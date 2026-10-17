import Foundation

/// Жанровая Семантическая Матрица: адаптивная генерация тем кино-эссе
/// на основе жанров TMDB, синопсиса и названия фильма.
/// Заменяет захардкоженный `universalFallbackConcepts()` (SOLID: OCP).
struct GenreThematicTaxonomy {

    /// Доминантный жанровый кластер на основе TMDB жанров
    enum GenreCluster: String, CaseIterable, Sendable {
        case romance       // Романтика, Мелодрама
        case drama         // Драма, Семейный
        case sciFi         // Фантастика, Фэнтези
        case thriller      // Триллер, Детектив, Нуар
        case crime         // Криминал, Гангстерский
        case action        // Боевик, Приключения
        case comedy        // Комедия
        case horror        // Ужасы
        case war           // Военный, Исторический
        case sports        // Спортивный, Биография
        case animation     // Мультфильм, Аниме
        case documentary   // Документальный
        case musical       // Мюзикл
        case universal     // Фолбэк
    }

    // MARK: - Определение жанрового кластера

    /// Определяет доминантный жанровый кластер из массива TMDB-жанров
    static func detectCluster(from genres: [String]) -> GenreCluster {
        let normalized = genres.map { $0.lowercased() }

        // Приоритетный порядок определения кластера
        if normalized.contains(where: { $0.contains("романт") || $0.contains("мелодрам") || $0.contains("romance") || $0.contains("melodrama") }) {
            return .romance
        }
        if normalized.contains(where: { $0.contains("крим") || $0.contains("crime") || $0.contains("гангстер") || $0.contains("gangster") || $0.contains("мафи") }) {
            return .crime
        }
        if normalized.contains(where: { $0.contains("трилл") || $0.contains("thriller") || $0.contains("детектив") || $0.contains("mystery") || $0.contains("нуар") }) {
            return .thriller
        }
        if normalized.contains(where: { $0.contains("фантаст") || $0.contains("sci-fi") || $0.contains("science fiction") || $0.contains("фэнтези") || $0.contains("fantasy") }) {
            return .sciFi
        }
        if normalized.contains(where: { $0.contains("ужас") || $0.contains("horror") }) {
            return .horror
        }
        if normalized.contains(where: { $0.contains("боевик") || $0.contains("action") || $0.contains("приключ") || $0.contains("adventure") }) {
            return .action
        }
        if normalized.contains(where: { $0.contains("воен") || $0.contains("war") || $0.contains("истори") || $0.contains("history") }) {
            return .war
        }
        if normalized.contains(where: { $0.contains("комед") || $0.contains("comedy") }) {
            return .comedy
        }
        if normalized.contains(where: { $0.contains("спорт") || $0.contains("sport") || $0.contains("биограф") || $0.contains("biography") }) {
            return .sports
        }
        if normalized.contains(where: { $0.contains("мультфильм") || $0.contains("animation") || $0.contains("аниме") || $0.contains("anime") }) {
            return .animation
        }
        if normalized.contains(where: { $0.contains("документ") || $0.contains("documentary") }) {
            return .documentary
        }
        if normalized.contains(where: { $0.contains("мюзикл") || $0.contains("musical") }) {
            return .musical
        }
        // Драма — проверяем последним, т.к. это самый общий жанр
        if normalized.contains(where: { $0.contains("драм") || $0.contains("drama") || $0.contains("семейн") || $0.contains("family") }) {
            return .drama
        }
        return .universal
    }

    // MARK: - Жанровые темы

    /// Возвращает массив глубоких адаптивных тем для конкретного жанрового кластера.
    /// Каждый кластер содержит 5 тем с уникальными слоганами и философскими тезисами.
    static func concepts(for cluster: GenreCluster) -> [ThematicConcept] {
        switch cluster {
        case .romance:
            return [
                ThematicConcept(word: "Время", tagline: "Любовь, которой не страшно расстояние, но страшно опоздать на одну секунду.", philosophicalPremise: "Время — единственный враг, которого невозможно победить, но можно обмануть, если успеешь сказать главное.", suggestedTitle: "Эта история докажет тебе, что опоздать на минуту — значит потерять целую жизнь.", accentColorHex: "#E8A0BF"),
                ThematicConcept(word: "Разлука", tagline: "Одиночество двоих, разделённых не километрами, а годами ожидания.", philosophicalPremise: "Настоящая близость не требует присутствия — она требует веры в то, что встреча ещё впереди.", suggestedTitle: "Почему расстояние между людьми измеряется не в метрах, а в невысказанных словах.", accentColorHex: "#C8A2C8"),
                ThematicConcept(word: "Судьба", tagline: "Случайных писем не бывает: как наши решения отзываются в жизнях тех, кого мы любим.", philosophicalPremise: "Каждый выбор, который мы считаем случайным, на самом деле — ответ на вопрос, который ещё не задан.", suggestedTitle: "Ты когда-нибудь задумывался, что твоя жизнь — это чей-то ответ на молитву?", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Ожидание", tagline: "Самое сложное испытание — не прийти сегодня, чтобы сохранить то, что будет завтра.", philosophicalPremise: "Терпение в любви — это не слабость. Это выбор верить в будущее, которого ты ещё не видишь.", suggestedTitle: "Ты способен ждать того, кого ещё не встретил?", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Прощение", tagline: "Отпустить прошлое — единственный способ впустить в жизнь будущее.", philosophicalPremise: "Пока ты держишься за обиду — ты запираешь дверь, за которой ждёт тот, кого ты ищешь.", suggestedTitle: "Почему отпустить — это не сдаться, а наконец начать жить.", accentColorHex: "#98D8C8")
            ]
        case .drama:
            return [
                ThematicConcept(word: "Выбор", tagline: "Каждое решение — это дверь. Ты не узнаешь, что за ней, пока не войдёшь.", philosophicalPremise: "Жизнь — не то, что с нами происходит. Жизнь — это цепочка выборов, которые мы делаем под давлением.", suggestedTitle: "Один выбор, который изменил всё. И этот фильм об этом.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Жертва", tagline: "Иногда единственный способ спасти кого-то — потерять себя.", philosophicalPremise: "Настоящая сила не в том, чтобы побеждать, а в том, чтобы отдать самое ценное ради другого.", suggestedTitle: "Ты готов отдать то, что тебе дороже всего?", accentColorHex: "#E50914"),
                ThematicConcept(word: "Правда", tagline: "Ложь защищает, но правда — единственное, что освобождает.", philosophicalPremise: "Мы строим стены из удобной лжи, не замечая, что они превращаются в тюрьму.", suggestedTitle: "Этот фильм покажет тебе цену каждого слова, которое ты не сказал.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Семья", tagline: "Кровь делает тебя родственником. Верность делает тебя семьёй.", philosophicalPremise: "Семья — это не биология. Это решение остаться рядом, когда весь мир уходит.", suggestedTitle: "Что значит быть семьёй, когда всё рушится вокруг?", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Достоинство", tagline: "Когда у тебя отнимают всё — остаётся только то, кем ты решил быть.", philosophicalPremise: "Достоинство человека проверяется в моменты, когда проще отказаться от себя.", suggestedTitle: "В этом фильме герой потерял всё, кроме одного.", accentColorHex: "#C8A2C8")
            ]
        case .sciFi:
            return [
                ThematicConcept(word: "Реальность", tagline: "Что если всё, во что ты веришь — всего лишь код, который кто-то написал?", philosophicalPremise: "Границы реальности определяются не физикой, а восприятием того, кто в неё верит.", suggestedTitle: "Этот фильм заставит тебя усомниться в реальности.", accentColorHex: "#00D4FF"),
                ThematicConcept(word: "Человечность", tagline: "Машина может думать. Но может ли она чувствовать?", philosophicalPremise: "Быть человеком — это не биология. Это способность страдать, любить и выбирать.", suggestedTitle: "Когда машина становится человечнее людей.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Граница", tagline: "Между прогрессом и катастрофой — одно решение учёного.", philosophicalPremise: "Каждый прорыв начинается с вопроса, ответ на который может уничтожить всё.", suggestedTitle: "Ты готов заплатить эту цену за прогресс?", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Память", tagline: "Ты — это твои воспоминания. Без них ты никто.", philosophicalPremise: "Память формирует личность, но что если твои воспоминания — не твои?", suggestedTitle: "Что останется от тебя, если стереть твою память?", accentColorHex: "#C8A2C8"),
                ThematicConcept(word: "Свобода", tagline: "Свобода — это не выбор из предложенных вариантов. Это создание нового.", philosophicalPremise: "Пока ты действуешь в рамках системы — ты часть системы. Свобода начинается за её пределами.", suggestedTitle: "Настоящая свобода страшнее любой тюрьмы.", accentColorHex: "#E50914")
            ]
        case .crime:
            return [
                ThematicConcept(word: "Власть", tagline: "Каждое завоёванное преимущество увеличивает тяжесть расплаты.", philosophicalPremise: "Власть — это не возможность командовать. Это готовность нести последствия каждого приказа.", suggestedTitle: "Цена того, чтобы быть во главе.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Лояльность", tagline: "В этом мире предательство — не вопрос морали, а вопрос времени.", philosophicalPremise: "Единственная валюта, которая имеет значение — это верность. И она не имеет цены, пока не будет куплена.", suggestedTitle: "Почему верность дороже любых денег.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Эго", tagline: "Человек громче всего спорит с тем, в чём уже проиграл себе.", philosophicalPremise: "Единственный способ освободиться — признать, что твой враг — это не другие люди, а ты сам.", suggestedTitle: "Этот фильм уничтожит твою гордость.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Обман", tagline: "Единственный способ стать умнее — играть с более умным противником.", philosophicalPremise: "Мастерство обмана — не ложь. Это умение показать противнику ровно то, что он хочет увидеть.", suggestedTitle: "Ты проиграешь, если не поймёшь эту разводку.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Расплата", tagline: "Рано или поздно за каждый шаг приходится платить.", philosophicalPremise: "В мире преступлений нет бесплатных ходов. Каждый выигрыш — это аванс на будущую расплату.", suggestedTitle: "Этот фильм покажет тебе, сколько стоит каждый грязный доллар.", accentColorHex: "#E50914")
            ]
        case .thriller:
            return [
                ThematicConcept(word: "Паранойя", tagline: "Самое страшное — не знать, кому верить. Включая самого себя.", philosophicalPremise: "Когда доверие уничтожено, каждый взгляд становится угрозой, а каждое слово — ловушкой.", suggestedTitle: "После этого фильма ты перестанешь доверять собственным глазам.", accentColorHex: "#1A1A2E"),
                ThematicConcept(word: "Контроль", tagline: "Ты думаешь, что управляешь ситуацией. Но это она управляет тобой.", philosophicalPremise: "Иллюзия контроля — самая опасная ловушка разума. Ты не видишь ниток, пока не попытаешься уйти.", suggestedTitle: "Ты контролируешь ситуацию? Или ситуация контролирует тебя?", accentColorHex: "#E50914"),
                ThematicConcept(word: "Тайна", tagline: "Правда не прячется. Она ждёт, пока ты будешь готов её увидеть.", philosophicalPremise: "Самые опасные тайны — те, которые мы скрываем от самих себя.", suggestedTitle: "Разгадка, которая заставит тебя пересмотреть этот фильм.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Выживание", tagline: "Когда на кону жизнь — мораль становится роскошью.", philosophicalPremise: "В экстремальных условиях человек узнаёт о себе правду, которую в обычной жизни скрывает.", suggestedTitle: "Что ты готов сделать, чтобы выжить?", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Справедливость", tagline: "Закон не всегда на стороне правды. Иногда правда берёт дело в свои руки.", philosophicalPremise: "Когда система не работает, единственный выбор — стать справедливостью самому.", suggestedTitle: "Справедливость по ту сторону закона.", accentColorHex: "#C8A2C8")
            ]
        case .action:
            return [
                ThematicConcept(word: "Мужество", tagline: "Не тот храбрый, кто не боится. А тот, кто боится и всё равно идёт вперёд.", philosophicalPremise: "Настоящее мужество — не отсутствие страха, а решение действовать, несмотря на него.", suggestedTitle: "Один человек против целого мира.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Долг", tagline: "Иногда единственный правильный выбор — самый тяжёлый.", philosophicalPremise: "Долг — это не приказ сверху. Это голос внутри, который не даёт тебе отступить.", suggestedTitle: "Когда отступить — не вариант.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Месть", tagline: "Месть — это яд, который ты пьёшь сам, надеясь отравить врага.", philosophicalPremise: "Жажда мести разрушает того, кто мстит, быстрее, чем того, кому мстят.", suggestedTitle: "Этот путь мести приведёт к неожиданному финалу.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Братство", tagline: "Настоящие братья — не те, с кем ты рос. А те, с кем ты выжил.", philosophicalPremise: "Связь, рождённая в огне, сильнее любых кровных уз.", suggestedTitle: "Почему боевое братство крепче всего на свете.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Цена победы", tagline: "Победа стоит ровно столько, сколько ты потерял по пути к ней.", philosophicalPremise: "Каждый трофей покрыт пылью того, чем пришлось пожертвовать.", suggestedTitle: "Ты даже не представляешь, сколько стоит эта победа.", accentColorHex: "#F5D020")
            ]
        case .comedy:
            return [
                ThematicConcept(word: "Абсурд", tagline: "Смех — единственное оружие против абсурда реальности.", philosophicalPremise: "Когда мир сходит с ума, единственный разумный ответ — засмеяться.", suggestedTitle: "Этот фильм смешной. Но за смехом скрывается кое-что пострашнее.", accentColorHex: "#FFD700"),
                ThematicConcept(word: "Маска", tagline: "За каждой улыбкой прячется история, которую никто не хочет слышать.", philosophicalPremise: "Мы надеваем маски не чтобы обмануть других, а чтобы не разрушить себя.", suggestedTitle: "За каждой шуткой в этом фильме — настоящая боль.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Искренность", tagline: "Быть собой — самый смелый и самый рискованный поступок.", philosophicalPremise: "Мир вознаграждает тех, кто притворяется. Но помнит тех, кто был настоящим.", suggestedTitle: "Почему быть собой — это самое сложное.", accentColorHex: "#98D8C8"),
                ThematicConcept(word: "Хаос", tagline: "Лучшие вещи в жизни случаются, когда всё идёт не по плану.", philosophicalPremise: "Контроль — иллюзия. Принятие хаоса — первый шаг к настоящей свободе.", suggestedTitle: "Когда всё летит к чертям — начинается настоящая жизнь.", accentColorHex: "#FF6B6B"),
                ThematicConcept(word: "Дружба", tagline: "Друг — это тот, кто видел тебя в самый нелепый момент и остался.", philosophicalPremise: "Настоящая дружба не требует причин. Она требует лишь присутствия в нужный момент.", suggestedTitle: "Этот фильм о дружбе, которую мы все заслужили.", accentColorHex: "#87CEEB")
            ]
        case .horror:
            return [
                ThematicConcept(word: "Страх", tagline: "Мы боимся не темноты. Мы боимся того, что она скрывает внутри нас.", philosophicalPremise: "Истинный ужас — не снаружи. Он живёт в уголках нашего собственного разума.", suggestedTitle: "Этот фильм покажет тебе, чего ты боишься на самом деле.", accentColorHex: "#1A1A2E"),
                ThematicConcept(word: "Грех", tagline: "Каждый грех требует расплаты. Вопрос — кто заплатит.", philosophicalPremise: "Мы пытаемся убежать от последствий, но прошлое всегда находит дорогу назад.", suggestedTitle: "Прошлое не отпускает. И этот фильм докажет.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Изоляция", tagline: "Самое страшное одиночество — когда ты заперт наедине с собой.", philosophicalPremise: "Изоляция обнажает сущность человека: то, что он прячет от мира, становится его единственной реальностью.", suggestedTitle: "Когда бежать некуда — остаёшься наедине с правдой.", accentColorHex: "#4A0E4E"),
                ThematicConcept(word: "Одержимость", tagline: "Грань между преданностью и безумием тоньше, чем кажется.", philosophicalPremise: "Одержимость начинается с любви. И заканчивается разрушением всего, что было дорого.", suggestedTitle: "Ты одержим — или просто не готов отпустить?", accentColorHex: "#C8A2C8"),
                ThematicConcept(word: "Жертвоприношение", tagline: "Чтобы что-то спасти, нужно чем-то пожертвовать.", philosophicalPremise: "В мире ужаса цена выживания всегда выше, чем кажется на первый взгляд.", suggestedTitle: "Чем ты готов пожертвовать, чтобы выбраться?", accentColorHex: "#E50914")
            ]
        case .war:
            return [
                ThematicConcept(word: "Долг", tagline: "На войне нет героев. Есть те, кто остался верен.", philosophicalPremise: "Долг — это не слепое подчинение. Это осознанный выбор стоять до конца.", suggestedTitle: "Что значит долг, когда вокруг — только смерть?", accentColorHex: "#556B2F"),
                ThematicConcept(word: "Человечность", tagline: "На войне первым погибает не тело. Первой погибает совесть.", philosophicalPremise: "Сохранить человечность в нечеловеческих условиях — это и есть настоящая победа.", suggestedTitle: "Война убивает не только тело. Она убивает душу.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Потеря", tagline: "Война не заканчивается, когда стихают выстрелы. Она живёт в тех, кто вернулся.", philosophicalPremise: "Цена мира — это жизни, которые никогда не вернутся. И те, кто несёт эту тяжесть вечно.", suggestedTitle: "Цена мира, о которой не говорят.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Братство", tagline: "В окопах нет чужих. Есть только свои.", philosophicalPremise: "Связь между солдатами глубже любой дружбы, потому что она скреплена общей смертью.", suggestedTitle: "Почему фронтовое братство сильнее всего.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Предательство", tagline: "Враг снаружи опасен. Враг внутри — смертелен.", philosophicalPremise: "На войне предательство — не нарушение кодекса. Это разрушение единственного, что ещё имеет значение.", suggestedTitle: "Удар в спину страшнее любой пули.", accentColorHex: "#1A1A2E")
            ]
        case .sports:
            return [
                ThematicConcept(word: "Воля", tagline: "Талант определяет потолок. Воля определяет, доберёшься ли ты до него.", philosophicalPremise: "Величие — это не отсутствие слабости. Это решение подняться каждый раз, когда падаешь.", suggestedTitle: "Этот человек отказался сдаваться. И вот что произошло.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Наставник", tagline: "За каждым чемпионом стоит тот, кто верил в него первым.", philosophicalPremise: "Наставничество — не передача техники. Это передача веры в себя.", suggestedTitle: "Без этого человека — не было бы чемпиона.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Преодоление", tagline: "Не важно, сколько раз ты упал. Важно, сколько раз ты поднялся.", philosophicalPremise: "Настоящая победа — не финишная лента. Это момент, когда ты решил не сдаваться.", suggestedTitle: "Ты никогда не узнаешь, насколько ты силён, пока сила — не единственное, что осталось.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Одержимость", tagline: "Грань между гениальностью и безумием проходит через спортзал.", philosophicalPremise: "Быть лучшим — это не талант. Это одержимость, которая сжигает всё остальное.", suggestedTitle: "Цена первого места, о которой молчат чемпионы.", accentColorHex: "#C8A2C8"),
                ThematicConcept(word: "Команда", tagline: "Один игрок побеждает в матче. Команда побеждает в чемпионате.", philosophicalPremise: "Величие команды — в способности каждого поставить общую цель выше личной.", suggestedTitle: "Почему один человек никогда не выиграет чемпионат.", accentColorHex: "#98D8C8")
            ]
        case .animation:
            return [
                ThematicConcept(word: "Взросление", tagline: "Вырасти — не значит потерять себя. Это значит найти себя заново.", philosophicalPremise: "Детство не заканчивается в определённом возрасте. Оно заканчивается, когда ты впервые делаешь выбор, за который отвечаешь сам.", suggestedTitle: "Этот мультфильм — не для детей. Он для каждого из нас.", accentColorHex: "#FFD700"),
                ThematicConcept(word: "Мечта", tagline: "Мечта — это не цель. Это компас, который показывает, кем ты можешь стать.", philosophicalPremise: "Мир говорит тебе: будь реалистом. Но единственные, кто меняет мир — те, кто отказался слушать.", suggestedTitle: "Почему мечтать — самая смелая вещь, которую ты можешь сделать.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Принятие", tagline: "Быть другим — не проклятие. Это суперсила, которую мир ещё не оценил.", philosophicalPremise: "Уникальность — это не то, что отделяет тебя от мира. Это то, что делает мир разнообразнее.", suggestedTitle: "Быть другим — это нормально. И этот фильм докажет.", accentColorHex: "#98D8C8"),
                ThematicConcept(word: "Потеря", tagline: "Иногда нужно потерять самое важное, чтобы понять, что у тебя есть.", philosophicalPremise: "Горе — не конец истории. Это начало нового понимания того, что значит любить.", suggestedTitle: "Эта сцена заставила плакать миллионы взрослых.", accentColorHex: "#C8A2C8"),
                ThematicConcept(word: "Фантазия", tagline: "Воображение — единственное место, где всё возможно.", philosophicalPremise: "В мире, который диктует правила, фантазия — единственный акт настоящей свободы.", suggestedTitle: "Почему этот мультфильм глубже, чем 90% взрослых драм.", accentColorHex: "#E8A0BF")
            ]
        case .documentary:
            return [
                ThematicConcept(word: "Правда", tagline: "Правда не всегда удобна. Но она единственная, что имеет значение.", philosophicalPremise: "Мир построен на историях, которые мы соглашаемся считать правдой. Но что если мы ошибаемся?", suggestedTitle: "Эта правда, которую от тебя скрывали.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Система", tagline: "Ты часть системы. Даже если думаешь, что свободен.", philosophicalPremise: "Понять систему — первый шаг. Перестать быть её частью — подвиг, на который решаются единицы.", suggestedTitle: "Как система управляет тобой — и ты этого не замечаешь.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Ответственность", tagline: "Знать и молчать — значит быть соучастником.", philosophicalPremise: "Информация — это власть. Но власть без ответственности — это катастрофа.", suggestedTitle: "После этого фильма ты не сможешь сказать: 'я не знал'.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Несправедливость", tagline: "Мир не справедлив. Вопрос — что ты с этим будешь делать.", philosophicalPremise: "Несправедливость существует не потому, что её создают злые люди, а потому, что хорошие молчат.", suggestedTitle: "Несправедливость, о которой нужно говорить.", accentColorHex: "#C8A2C8"),
                ThematicConcept(word: "Надежда", tagline: "Даже в самых тёмных историях есть лучик того, что может быть лучше.", philosophicalPremise: "Надежда — не наивность. Это осознанное решение верить в лучшее, когда все факты говорят об обратном.", suggestedTitle: "Почему эта история даёт надежду.", accentColorHex: "#98D8C8")
            ]
        case .musical:
            return [
                ThematicConcept(word: "Страсть", tagline: "Музыка — единственный язык, который не нуждается в переводе.", philosophicalPremise: "Страсть к искусству — не хобби. Это способ существования, без которого жизнь теряет цвет.", suggestedTitle: "Когда музыка говорит то, что не могут слова.", accentColorHex: "#E8A0BF"),
                ThematicConcept(word: "Мечта", tagline: "Мечта стоит ровно столько, сколько ты готов за неё заплатить.", philosophicalPremise: "Путь к мечте вымощен отказами, провалами и бессонными ночами. Но другого пути нет.", suggestedTitle: "Цена мечты, которую никто не готов платить.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Любовь", tagline: "Любовь и искусство требуют одного — отдать себя без остатка.", philosophicalPremise: "Выбор между любовью и мечтой — самый жестокий вопрос, на который нет правильного ответа.", suggestedTitle: "Любовь или мечта? Этот фильм заставит тебя выбрать.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Свобода", tagline: "Танец — это когда тело говорит то, что душа не может выразить словами.", philosophicalPremise: "Настоящая свобода — это момент, когда ты перестаёшь заботиться о мнении зала.", suggestedTitle: "Свобода, которая рождается на сцене.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Трансформация", tagline: "Музыка не меняет мир. Она меняет людей, которые меняют мир.", philosophicalPremise: "Каждая песня — это маленькая революция внутри того, кто её слышит.", suggestedTitle: "Эта мелодия изменит твоё представление о жизни.", accentColorHex: "#C8A2C8")
            ]
        case .universal:
            // Динамический универсальный фолбэк — НЕ привязан к конкретному жанру
            return [
                ThematicConcept(word: "Выбор", tagline: "Каждое решение — это развилка, которая определяет, кем ты станешь.", philosophicalPremise: "Мы — сумма наших выборов. Не обстоятельств, не удачи, не таланта — только выборов.", suggestedTitle: "Один выбор, который определил всё.", accentColorHex: "#F5D020"),
                ThematicConcept(word: "Цена", tagline: "У всего есть цена. Вопрос — готов ли ты платить.", philosophicalPremise: "Самые важные вещи в жизни не бесплатны. Но валюта — не деньги, а то, чем ты жертвуешь.", suggestedTitle: "Цена, которую тебе придётся заплатить.", accentColorHex: "#E50914"),
                ThematicConcept(word: "Иллюзия", tagline: "Мы видим мир не таким, какой он есть, а таким, какими являемся мы сами.", philosophicalPremise: "Иллюзия комфорта опаснее любой угрозы. Пока ты в ней — ты не замечаешь, что уже проиграл.", suggestedTitle: "Иллюзия, которая управляет твоей жизнью.", accentColorHex: "#C8A2C8"),
                ThematicConcept(word: "Трансформация", tagline: "Ты не можешь стать новым, пока не отпустишь старого.", philosophicalPremise: "Настоящая перемена начинается с болезненного признания: тот, кем ты был — больше не работает.", suggestedTitle: "Перемена, после которой нет пути назад.", accentColorHex: "#87CEEB"),
                ThematicConcept(word: "Смысл", tagline: "Смысл жизни не в том, чтобы найти ответ. А в том, чтобы не перестать искать.", philosophicalPremise: "Мы ищем смысл вовне, но он всегда был внутри — в тех, кого мы любим, и в том, что мы создаём.", suggestedTitle: "Этот фильм заставит тебя задуматься о главном.", accentColorHex: "#98D8C8")
            ]
        }
    }

    // MARK: - Адаптивный синтез

    /// Синтезирует адаптивные темы для конкретного фильма: доминирующий жанровый кластер
    /// плюс 1-2 темы из вторичного. `movieTitle`/`overview` из сигнатуры ушли — матрица
    /// описывает жанры, а не фильм, и проза о конкретном фильме здесь появилась бы случайно.
    static func synthesizeAdaptiveConcepts(genres: [String]) -> [ThematicConcept] {
        let cluster = detectCluster(from: genres)
        var result = concepts(for: cluster)

        // Для фильмов с несколькими жанрами, добавляем 1-2 темы из вторичного кластера
        if genres.count >= 2 {
            let secondaryGenres = Array(genres.dropFirst())
            let secondaryCluster = detectCluster(from: secondaryGenres)
            if secondaryCluster != cluster && secondaryCluster != .universal {
                let secondaryThemes = concepts(for: secondaryCluster)
                let existingWords = Set(result.map { $0.word.lowercased() })
                let additional = secondaryThemes.filter { !existingWords.contains($0.word.lowercased()) }.prefix(2)
                result.append(contentsOf: additional)
            }
        }

        return result
    }
}

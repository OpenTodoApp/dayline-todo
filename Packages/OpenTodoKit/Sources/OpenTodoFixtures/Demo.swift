import Foundation
import OpenTodoModel

/// A language the onboarding demo is written in.
///
/// English and German take their everyday tasks from the sample data (``FixtureLanguage``),
/// so their IDs are the sample's. Every other language translates the same English tasks
/// and keeps their dates, labels, places and reminders, with IDs such as
/// `fixture-zh-Hans-buy-milk` and `demo-zh-Hans-visit`. To add a language, add the case
/// and its texts in `DemoText`; `DemoTests` checks it against English.
public enum DemoLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case german = "de"
    case simplifiedChinese = "zh-Hans"
    case spanish = "es"
    case french = "fr"
    case italian = "it"
    case brazilianPortuguese = "pt-BR"
    case japanese = "ja"
    case korean = "ko"
    case traditionalChinese = "zh-Hant"
    case arabic = "ar"
    case hindi = "hi"
    case russian = "ru"
    case turkish = "tr"
    case dutch = "nl"
    case polish = "pl"

    /// The demo for an interface in `locale`, or English when the demo isn't written in it.
    /// Chinese follows its script: zh-CN and zh-SG read Simplified, zh-TW, zh-HK and zh-MO
    /// Traditional Chinese.
    public init(locale: Locale) {
        let identifier = BundledLanguage.match(locale.language, in: Self.allCases.map(\.rawValue))
        self = identifier.flatMap { Self(rawValue: $0) } ?? .english
    }

    public init(_ language: FixtureLanguage) {
        switch language {
        case .english: self = .english
        case .german: self = .german
        }
    }

    /// The language of the sample data the demo takes its everyday tasks from; `nil` when
    /// they are translated from English.
    public var fixtureLanguage: FixtureLanguage? {
        switch self {
        case .english: .english
        case .german: .german
        default: nil
        }
    }
}

extension Fixtures {
    /// The everyday tasks of the sample data that the demo shows next to the blog.
    public static let demoEverydayTasks: [SampleTask] = [
        .buyMilk, .renewPassport, .callPlumber, .packGymBag, .dentist, .libraryBooks, .waterPlants,
    ]

    /// The local onboarding demo in English or German. Public links are Markdown in notes,
    /// opened only on tap.
    public static func demo(
        _ language: FixtureLanguage,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> FixtureDataset {
        demo(in: DemoLanguage(language), now: now, calendar: calendar)
    }

    /// The local onboarding demo: the blog's tasks for today and later, and everyday tasks
    /// with a project, a label, places and a reminder. Public links are Markdown in notes,
    /// opened only on tap.
    public static func demo(
        in language: DemoLanguage,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> FixtureDataset {
        let text = DemoText(language)
        let everyday = demoEverydayData(language, text: text, now: now, calendar: calendar)
        let today = CalendarDay(now, in: calendar)
        let blog = Project(id: ProjectID("demo-\(language.rawValue)-blog"), name: "Caschys Blog", position: 0)
        let homepage = "https://stadt-bremerhaven.de/"

        func task(_ key: String, _ title: String, notes: String, day: Int?, order: Int) -> TaskItem {
            TaskItem(
                id: TaskID("demo-\(language.rawValue)-\(key)"),
                title: title,
                notes: notes,
                due: day.map { .allDay(today.adding(days: $0)) },
                projectID: blog.id,
                createdAt: now,
                position: Double(order * 1_000))
        }

        let google = "https://www.google.com/preferences/source?q=stadt-bremerhaven.de"
        let blogTasks = [
            task("visit", text.visit, notes: "[stadt-bremerhaven.de](\(homepage))", day: 0, order: 1),
            task("read", text.read, notes: "[\(text.latestArticles)](\(homepage))", day: 0, order: 2),
            task("google", text.google, notes: "[\(text.chooseSource)](\(google))", day: 0, order: 3),
            task("social", text.social,
                 notes: """
                 - [WhatsApp](https://whatsapp.com/channel/0029VaClcb18vd1FzweP7r2p)
                 - [Threads](https://www.threads.net/caschysblog)
                 - [Facebook](https://www.facebook.com/CaschysBlog)
                 - [X](https://x.com/caschysblog)
                 """, day: 0, order: 4),
            task("review", text.review, notes: "[\(text.reviews)](\(homepage)tag/testberichte/)", day: 1, order: 5),
            task("rss", text.rss, notes: "[\(text.rssFeed)](\(homepage)feed/)", day: nil, order: 6),
        ]

        return FixtureDataset(
            projects: [blog] + everyday.projects,
            tasks: blogTasks + everyday.tasks,
            labels: everyday.labels,
            places: everyday.places,
            reminders: everyday.reminders)
    }

    /// What the demo's address search finds: invented places as in
    /// ``placeSearchCatalog(_:)``, in the demo's language.
    public static func demoPlaceSearchCatalog(_ language: DemoLanguage) -> [PlaceSearchResult] {
        if let fixture = language.fixtureLanguage { return placeSearchCatalog(fixture) }
        let english = placeSearchCatalog(.english)
        return zip(english, DemoText(language).placeSearch).map { result, texts in
            PlaceSearchResult(name: texts.name, address: texts.address, coordinate: result.coordinate)
        }
    }

    /// The Home project, the everyday tasks, every label and place, and the tasks' reminders:
    /// the sample's in English and German, a translation of the English ones otherwise.
    private static func demoEverydayData(
        _ language: DemoLanguage, text: DemoText, now: Date, calendar: Calendar
    ) -> FixtureDataset {
        let source = language.fixtureLanguage ?? .english
        let sample = sample(source, now: now, calendar: calendar)
        let ids = Set(demoEverydayTasks.map { $0.id(source) })
        let data = FixtureDataset(
            projects: sample.projects.filter { $0.id == SampleProject.home.id(source) },
            tasks: sample.tasks.filter { ids.contains($0.id) },
            labels: sample.labels,
            places: sample.places,
            reminders: sample.reminders.filter { ids.contains($0.taskID) })
        guard language.fixtureLanguage == nil else { return data }

        let prefix = "fixture-\(source.rawValue)-"
        func localized<Tag>(_ id: Identifier<Tag>) -> Identifier<Tag> {
            guard id.rawValue.hasPrefix(prefix) else { return id }
            return Identifier("fixture-\(language.rawValue)-" + id.rawValue.dropFirst(prefix.count))
        }

        return FixtureDataset(
            projects: data.projects.map { project in
                var project = project
                project.id = localized(project.id)
                project.name = text.home
                project.parentID = project.parentID.map(localized)
                return project
            },
            tasks: data.tasks.map { task in
                var task = task
                let name = SampleTask.allCases.first { $0.id(source) == task.id }
                task.id = localized(task.id)
                task.title = name.flatMap { text.tasks[$0] } ?? task.title
                task.projectID = task.projectID.map(localized)
                task.sectionID = task.sectionID.map(localized)
                task.parentID = task.parentID.map(localized)
                task.labelIDs = task.labelIDs.map(localized)
                if var location = task.location {
                    location.name = name.flatMap { text.taskLocations[$0] } ?? location.name
                    location.placeID = location.placeID.map(localized)
                    task.location = location
                }
                return task
            },
            labels: data.labels.map { label in
                var label = label
                label.name = SampleLabel.allCases.first { $0.id(source) == label.id }
                    .flatMap { text.labels[$0] } ?? label.name
                label.id = localized(label.id)
                return label
            },
            places: data.places.map { place in
                var place = place
                if let key = SamplePlace.allCases.first(where: { $0.id(source) == place.id }),
                    let texts = text.places[key]
                {
                    place.name = texts.name
                    place.address = texts.address
                }
                place.id = localized(place.id)
                return place
            },
            reminders: data.reminders.map { reminder in
                var reminder = reminder
                reminder.id = localized(reminder.id)
                reminder.taskID = localized(reminder.taskID)
                return reminder
            })
    }
}

/// The demo's texts. Places and addresses are invented; the blog and its links are real.
private struct DemoText {
    var visit, read, google, social, review, rss: String
    var latestArticles, chooseSource, reviews, rssFeed: String
    /// For the languages that translate the English sample: the Home project, the everyday
    /// tasks, the names of the tasks' typed locations, the labels and the saved places.
    var home = ""
    var tasks: [Fixtures.SampleTask: String] = [:]
    var taskLocations: [Fixtures.SampleTask: String] = [:]
    var labels: [Fixtures.SampleLabel: String] = [:]
    var places: [Fixtures.SamplePlace: (name: String, address: String)] = [:]
    /// The address search's results, in the order of the English ones.
    var placeSearch: [(name: String, address: String)] = []

    init(_ language: DemoLanguage) {
        switch language {
        case .english:
            visit = "Visit Caschy’s blog"
            read = "Read an article on Caschy’s blog"
            google = "Add Caschy’s blog as a preferred source on Google"
            social = "Follow Caschy’s blog on social media"
            review = "Read a review before my next purchase"
            rss = "Add Caschy’s blog to my RSS reader"
            latestArticles = "Latest articles"
            chooseSource = "Choose source"
            reviews = "Reviews"
            rssFeed = "RSS feed"
        case .german:
            visit = "Caschys Blog besuchen"
            read = "Einen Artikel auf Caschys Blog lesen"
            google = "Caschys Blog bei Google als bevorzugte Quelle festlegen"
            social = "Socials von Caschys Blog abonnieren"
            review = "Einen Testbericht für die nächste Anschaffung lesen"
            rss = "Caschys Blog im RSS-Reader abonnieren"
            latestArticles = "Neueste Artikel"
            chooseSource = "Quelle auswählen"
            reviews = "Testberichte"
            rssFeed = "RSS-Feed"
        case .simplifiedChinese:
            visit = "访问 Caschys Blog"
            read = "在 Caschys Blog 上读一篇文章"
            google = "在 Google 上将 Caschys Blog 设为首选来源"
            social = "在社交媒体上关注 Caschys Blog"
            review = "下次购物前先读一篇评测"
            rss = "在 RSS 阅读器中订阅 Caschys Blog"
            latestArticles = "最新文章"
            chooseSource = "选择来源"
            reviews = "评测"
            rssFeed = "RSS 订阅源"
            home = "家里"
            tasks = [
                .buyMilk: "买牛奶", .renewPassport: "换发护照", .callPlumber: "打电话请水管工修厨房漏水的水龙头",
                .packGymBag: "收拾健身包", .dentist: "看牙医", .libraryBooks: "去图书馆还书", .waterPlants: "给花浇水",
            ]
            taskLocations = [.renewPassport: "出入境办证大厅", .libraryBooks: "图书馆"]
            labels = [.errands: "外出办事", .phone: "电话", .waiting: "等待别人回复"]
            places = [
                .postOffice: ("邮局", "示例市示例路 1 号"), .gym: ("健身房", "示例市样板街 5 号"),
                .office: ("办公室", "示例市占位大道 10 号"), .oldFlat: ("旧公寓", "示例市虚构巷 7 号"),
            ]
            placeSearch = [
                ("邮局", "示例市示例路 1 号"), ("市场广场邮局", "示例市市场广场 3 号"), ("快递柜", "示例市示例路 12 号"),
                ("五金店", "示例市样板路 20 号"), ("园艺中心", "示例市占位大道 8 号"),
            ]
        case .spanish:
            visit = "Visitar el blog de Caschy"
            read = "Leer un artículo en el blog de Caschy"
            google = "Añadir el blog de Caschy como fuente preferida en Google"
            social = "Seguir el blog de Caschy en redes sociales"
            review = "Leer una reseña antes de mi próxima compra"
            rss = "Añadir el blog de Caschy a mi lector de RSS"
            latestArticles = "Últimos artículos"
            chooseSource = "Elegir fuente"
            reviews = "Reseñas"
            rssFeed = "Feed RSS"
            home = "Casa"
            tasks = [
                .buyMilk: "Comprar leche",
                .renewPassport: "Renovar el pasaporte",
                .callPlumber: "Llamar al fontanero por el grifo de la cocina que gotea",
                .packGymBag: "Preparar la bolsa del gimnasio",
                .dentist: "Cita con el dentista",
                .libraryBooks: "Devolver los libros a la biblioteca",
                .waterPlants: "Regar las plantas",
            ]
            taskLocations = [.renewPassport: "Oficina de pasaportes", .libraryBooks: "Biblioteca"]
            labels = [.errands: "Recados", .phone: "Teléfono", .waiting: "Esperando la respuesta de otra persona"]
            places = [
                .postOffice: ("Correos", "Calle Ejemplo 1, Villaejemplo"),
                .gym: ("Gimnasio", "Avenida Muestra 5, Villaejemplo"),
                .office: ("Oficina", "Paseo Ficticio 10, Villaejemplo"),
                .oldFlat: ("Piso antiguo", "Calle Inventada 7, Villaejemplo"),
            ]
            placeSearch = [
                ("Correos", "Calle Ejemplo 1, Villaejemplo"),
                ("Correos de la Plaza Mayor", "Plaza Mayor 3, Villaejemplo"),
                ("Taquilla de paquetes", "Calle Ejemplo 12, Villaejemplo"),
                ("Ferretería", "Avenida Muestra 20, Villaejemplo"),
                ("Vivero", "Paseo Ficticio 8, Villaejemplo"),
            ]
        case .french:
            visit = "Visiter le blog de Caschy"
            read = "Lire un article sur le blog de Caschy"
            google = "Ajouter le blog de Caschy comme source préférée sur Google"
            social = "Suivre le blog de Caschy sur les réseaux sociaux"
            review = "Lire un test avant mon prochain achat"
            rss = "Ajouter le blog de Caschy à mon lecteur RSS"
            latestArticles = "Derniers articles"
            chooseSource = "Choisir la source"
            reviews = "Tests"
            rssFeed = "Flux RSS"
            home = "Maison"
            tasks = [
                .buyMilk: "Acheter du lait",
                .renewPassport: "Renouveler le passeport",
                .callPlumber: "Appeler le plombier pour le robinet de la cuisine qui fuit",
                .packGymBag: "Préparer le sac de sport",
                .dentist: "Rendez-vous chez le dentiste",
                .libraryBooks: "Rendre les livres à la bibliothèque",
                .waterPlants: "Arroser les plantes",
            ]
            taskLocations = [.renewPassport: "Mairie", .libraryBooks: "Bibliothèque"]
            labels = [.errands: "Courses", .phone: "Téléphone", .waiting: "En attente d’une réponse de quelqu’un d’autre"]
            places = [
                .postOffice: ("Bureau de poste", "1 rue de l’Exemple, Villexemple"),
                .gym: ("Salle de sport", "5 avenue du Modèle, Villexemple"),
                .office: ("Bureau", "10 boulevard Fictif, Villexemple"),
                .oldFlat: ("Ancien appartement", "7 impasse Imaginaire, Villexemple"),
            ]
            placeSearch = [
                ("Bureau de poste", "1 rue de l’Exemple, Villexemple"),
                ("Bureau de poste de la place du Marché", "3 place du Marché, Villexemple"),
                ("Consigne à colis", "12 rue de l’Exemple, Villexemple"),
                ("Quincaillerie", "20 avenue du Modèle, Villexemple"),
                ("Jardinerie", "8 boulevard Fictif, Villexemple"),
            ]
        case .italian:
            visit = "Visitare il blog di Caschy"
            read = "Leggere un articolo sul blog di Caschy"
            google = "Aggiungere il blog di Caschy come fonte preferita su Google"
            social = "Seguire il blog di Caschy sui social"
            review = "Leggere una recensione prima del prossimo acquisto"
            rss = "Aggiungere il blog di Caschy al lettore RSS"
            latestArticles = "Ultimi articoli"
            chooseSource = "Scegli la fonte"
            reviews = "Recensioni"
            rssFeed = "Feed RSS"
            home = "Casa"
            tasks = [
                .buyMilk: "Comprare il latte",
                .renewPassport: "Rinnovare il passaporto",
                .callPlumber: "Chiamare l’idraulico per il rubinetto della cucina che gocciola",
                .packGymBag: "Preparare la borsa della palestra",
                .dentist: "Appuntamento dal dentista",
                .libraryBooks: "Restituire i libri in biblioteca",
                .waterPlants: "Annaffiare le piante",
            ]
            taskLocations = [.renewPassport: "Questura", .libraryBooks: "Biblioteca"]
            labels = [.errands: "Commissioni", .phone: "Telefono", .waiting: "In attesa di una risposta da qualcun altro"]
            places = [
                .postOffice: ("Ufficio postale", "Via Esempio 1, Paese Esempio"),
                .gym: ("Palestra", "Viale Campione 5, Paese Esempio"),
                .office: ("Ufficio", "Corso Fittizio 10, Paese Esempio"),
                .oldFlat: ("Vecchio appartamento", "Vicolo Immaginario 7, Paese Esempio"),
            ]
            placeSearch = [
                ("Ufficio postale", "Via Esempio 1, Paese Esempio"),
                ("Ufficio postale di Piazza del Mercato", "Piazza del Mercato 3, Paese Esempio"),
                ("Armadietto pacchi", "Via Esempio 12, Paese Esempio"),
                ("Ferramenta", "Viale Campione 20, Paese Esempio"),
                ("Vivaio", "Corso Fittizio 8, Paese Esempio"),
            ]
        case .brazilianPortuguese:
            visit = "Visitar o blog do Caschy"
            read = "Ler um artigo no blog do Caschy"
            google = "Adicionar o blog do Caschy como fonte preferida no Google"
            social = "Seguir o blog do Caschy nas redes sociais"
            review = "Ler uma análise antes da minha próxima compra"
            rss = "Adicionar o blog do Caschy ao meu leitor de RSS"
            latestArticles = "Artigos mais recentes"
            chooseSource = "Escolher fonte"
            reviews = "Análises"
            rssFeed = "Feed RSS"
            home = "Casa"
            tasks = [
                .buyMilk: "Comprar leite",
                .renewPassport: "Renovar o passaporte",
                .callPlumber: "Ligar para o encanador por causa da torneira da cozinha pingando",
                .packGymBag: "Arrumar a mochila da academia",
                .dentist: "Consulta no dentista",
                .libraryBooks: "Devolver os livros na biblioteca",
                .waterPlants: "Regar as plantas",
            ]
            taskLocations = [.renewPassport: "Posto de emissão de passaportes", .libraryBooks: "Biblioteca"]
            labels = [.errands: "Tarefas na rua", .phone: "Telefone", .waiting: "Aguardando a resposta de outra pessoa"]
            places = [
                .postOffice: ("Correios", "Rua Exemplo, 1, Cidade Exemplo"),
                .gym: ("Academia", "Avenida Modelo, 5, Cidade Exemplo"),
                .office: ("Escritório", "Alameda Fictícia, 10, Cidade Exemplo"),
                .oldFlat: ("Apartamento antigo", "Travessa Imaginária, 7, Cidade Exemplo"),
            ]
            placeSearch = [
                ("Correios", "Rua Exemplo, 1, Cidade Exemplo"),
                ("Agência dos Correios da Praça do Mercado", "Praça do Mercado, 3, Cidade Exemplo"),
                ("Armário de encomendas", "Rua Exemplo, 12, Cidade Exemplo"),
                ("Loja de ferragens", "Avenida Modelo, 20, Cidade Exemplo"),
                ("Viveiro de plantas", "Alameda Fictícia, 8, Cidade Exemplo"),
            ]
        case .japanese:
            visit = "Caschys Blog にアクセスする"
            read = "Caschys Blog の記事を読む"
            google = "Google で Caschys Blog を優先ソースに追加する"
            social = "SNS で Caschys Blog をフォローする"
            review = "次の買い物の前にレビューを読む"
            rss = "Caschys Blog を RSS リーダーに追加する"
            latestArticles = "最新の記事"
            chooseSource = "ソースを選択"
            reviews = "レビュー"
            rssFeed = "RSS フィード"
            home = "自宅"
            tasks = [
                .buyMilk: "牛乳を買う", .renewPassport: "パスポートを更新する",
                .callPlumber: "台所の水漏れする蛇口のことで水道業者に電話する", .packGymBag: "ジムのバッグを用意する",
                .dentist: "歯医者の予約", .libraryBooks: "図書館に本を返す", .waterPlants: "植物に水をやる",
            ]
            taskLocations = [.renewPassport: "パスポートセンター", .libraryBooks: "図書館"]
            labels = [.errands: "用事", .phone: "電話", .waiting: "ほかの人の返事待ち"]
            places = [
                .postOffice: ("郵便局", "サンプル市見本町 1-1"), .gym: ("ジム", "サンプル市模範通り 5"),
                .office: ("オフィス", "サンプル市架空大通り 10"), .oldFlat: ("前のアパート", "サンプル市想像横丁 7"),
            ]
            placeSearch = [
                ("郵便局", "サンプル市見本町 1-1"), ("市場広場郵便局", "サンプル市市場広場 3"),
                ("宅配ボックス", "サンプル市見本町 1-12"), ("ホームセンター", "サンプル市模範通り 20"),
                ("園芸店", "サンプル市架空大通り 8"),
            ]
        case .korean:
            visit = "Caschys Blog 방문하기"
            read = "Caschys Blog에서 기사 읽기"
            google = "Google에서 Caschys Blog를 선호 소스로 추가하기"
            social = "소셜 미디어에서 Caschys Blog 팔로우하기"
            review = "다음 구매 전에 리뷰 읽기"
            rss = "RSS 리더에 Caschys Blog 추가하기"
            latestArticles = "최신 기사"
            chooseSource = "소스 선택"
            reviews = "리뷰"
            rssFeed = "RSS 피드"
            home = "집"
            tasks = [
                .buyMilk: "우유 사기", .renewPassport: "여권 갱신하기",
                .callPlumber: "물이 새는 주방 수도꼭지 때문에 배관공에게 전화하기", .packGymBag: "운동 가방 챙기기",
                .dentist: "치과 예약", .libraryBooks: "도서관에 책 반납하기", .waterPlants: "화분에 물 주기",
            ]
            taskLocations = [.renewPassport: "여권 민원실", .libraryBooks: "도서관"]
            labels = [.errands: "볼일", .phone: "전화", .waiting: "다른 사람의 답변 대기 중"]
            places = [
                .postOffice: ("우체국", "예시시 예시로 1"), .gym: ("헬스장", "예시시 견본대로 5"),
                .office: ("사무실", "예시시 가상길 10"), .oldFlat: ("예전 아파트", "예시시 상상골목 7"),
            ]
            placeSearch = [
                ("우체국", "예시시 예시로 1"), ("시장광장 우체국", "예시시 시장광장 3"), ("택배 보관함", "예시시 예시로 12"),
                ("철물점", "예시시 견본대로 20"), ("원예 센터", "예시시 가상길 8"),
            ]
        case .traditionalChinese:
            visit = "造訪 Caschys Blog"
            read = "在 Caschys Blog 上讀一篇文章"
            google = "在 Google 上將 Caschys Blog 設為偏好來源"
            social = "在社群媒體上追蹤 Caschys Blog"
            review = "下次購物前先讀一篇評測"
            rss = "在 RSS 閱讀器中訂閱 Caschys Blog"
            latestArticles = "最新文章"
            chooseSource = "選擇來源"
            reviews = "評測"
            rssFeed = "RSS 訂閱源"
            home = "家裡"
            tasks = [
                .buyMilk: "買牛奶", .renewPassport: "換發護照", .callPlumber: "打電話請水電師傅修廚房漏水的水龍頭",
                .packGymBag: "整理健身包", .dentist: "看牙醫", .libraryBooks: "去圖書館還書", .waterPlants: "幫花澆水",
            ]
            taskLocations = [.renewPassport: "護照申辦櫃台", .libraryBooks: "圖書館"]
            labels = [.errands: "外出辦事", .phone: "電話", .waiting: "等待別人回覆"]
            places = [
                .postOffice: ("郵局", "範例市範例路 1 號"), .gym: ("健身房", "範例市樣板街 5 號"),
                .office: ("辦公室", "範例市虛構大道 10 號"), .oldFlat: ("舊公寓", "範例市想像巷 7 號"),
            ]
            placeSearch = [
                ("郵局", "範例市範例路 1 號"), ("市場廣場郵局", "範例市市場廣場 3 號"), ("包裹寄物櫃", "範例市範例路 12 號"),
                ("五金行", "範例市樣板路 20 號"), ("園藝中心", "範例市虛構大道 8 號"),
            ]
        case .arabic:
            visit = "زيارة Caschys Blog"
            read = "قراءة مقال على Caschys Blog"
            google = "إضافة Caschys Blog كمصدر مفضّل على Google"
            social = "متابعة Caschys Blog على وسائل التواصل الاجتماعي"
            review = "قراءة مراجعة قبل عملية الشراء القادمة"
            rss = "إضافة Caschys Blog إلى قارئ RSS"
            latestArticles = "أحدث المقالات"
            chooseSource = "اختيار المصدر"
            reviews = "المراجعات"
            rssFeed = "موجز RSS"
            home = "المنزل"
            tasks = [
                .buyMilk: "شراء الحليب", .renewPassport: "تجديد جواز السفر",
                .callPlumber: "الاتصال بالسبّاك بسبب تسرّب صنبور المطبخ", .packGymBag: "تجهيز حقيبة النادي الرياضي",
                .dentist: "موعد طبيب الأسنان", .libraryBooks: "إعادة الكتب إلى المكتبة", .waterPlants: "سقي النباتات",
            ]
            taskLocations = [.renewPassport: "مكتب الجوازات", .libraryBooks: "المكتبة"]
            labels = [.errands: "مهام خارجية", .phone: "مكالمات", .waiting: "بانتظار رد من الآخرين"]
            places = [
                .postOffice: ("مكتب البريد", "شارع المثال 1، مدينة النموذج"),
                .gym: ("النادي الرياضي", "جادة العيّنة 5، مدينة النموذج"),
                .office: ("المكتب", "طريق الافتراض 10، مدينة النموذج"),
                .oldFlat: ("الشقة القديمة", "زقاق الخيال 7، مدينة النموذج"),
            ]
            placeSearch = [
                ("مكتب البريد", "شارع المثال 1، مدينة النموذج"),
                ("مكتب بريد ساحة السوق", "ساحة السوق 3، مدينة النموذج"),
                ("خزانة الطرود", "شارع المثال 12، مدينة النموذج"),
                ("متجر الأدوات", "جادة العيّنة 20، مدينة النموذج"),
                ("مشتل الحدائق", "طريق الافتراض 8، مدينة النموذج"),
            ]
        case .hindi:
            visit = "Caschys Blog पर जाना"
            read = "Caschys Blog पर एक लेख पढ़ना"
            google = "Google पर Caschys Blog को पसंदीदा स्रोत के रूप में जोड़ना"
            social = "सोशल मीडिया पर Caschys Blog को फ़ॉलो करना"
            review = "अगली ख़रीदारी से पहले एक रिव्यू पढ़ना"
            rss = "Caschys Blog को अपने RSS रीडर में जोड़ना"
            latestArticles = "नवीनतम लेख"
            chooseSource = "स्रोत चुनें"
            reviews = "रिव्यू"
            rssFeed = "RSS फ़ीड"
            home = "घर"
            tasks = [
                .buyMilk: "दूध ख़रीदना", .renewPassport: "पासपोर्ट रिन्यू करवाना",
                .callPlumber: "रसोई के टपकते नल के लिए प्लंबर को फ़ोन करना", .packGymBag: "जिम बैग तैयार करना",
                .dentist: "डेंटिस्ट का अपॉइंटमेंट", .libraryBooks: "लाइब्रेरी में किताबें लौटाना",
                .waterPlants: "पौधों को पानी देना",
            ]
            taskLocations = [.renewPassport: "पासपोर्ट कार्यालय", .libraryBooks: "लाइब्रेरी"]
            labels = [.errands: "बाहर के काम", .phone: "फ़ोन", .waiting: "दूसरों के जवाब की प्रतीक्षा"]
            places = [
                .postOffice: ("डाकघर", "उदाहरण मार्ग 1, नमूना नगर"),
                .gym: ("जिम", "नमूना मार्ग 5, नमूना नगर"),
                .office: ("ऑफ़िस", "काल्पनिक मार्ग 10, नमूना नगर"),
                .oldFlat: ("पुराना फ़्लैट", "कल्पना गली 7, नमूना नगर"),
            ]
            placeSearch = [
                ("डाकघर", "उदाहरण मार्ग 1, नमूना नगर"),
                ("बाज़ार चौक डाकघर", "बाज़ार चौक 3, नमूना नगर"),
                ("पार्सल लॉकर", "उदाहरण मार्ग 12, नमूना नगर"),
                ("हार्डवेयर की दुकान", "नमूना मार्ग 20, नमूना नगर"),
                ("गार्डन सेंटर", "काल्पनिक मार्ग 8, नमूना नगर"),
            ]
        case .russian:
            visit = "Зайти в Caschys Blog"
            read = "Прочитать статью в Caschys Blog"
            google = "Добавить Caschys Blog в предпочитаемые источники Google"
            social = "Подписаться на Caschys Blog в соцсетях"
            review = "Прочитать обзор перед следующей покупкой"
            rss = "Добавить Caschys Blog в RSS-ридер"
            latestArticles = "Последние статьи"
            chooseSource = "Выбрать источник"
            reviews = "Обзоры"
            rssFeed = "RSS-лента"
            home = "Дом"
            tasks = [
                .buyMilk: "Купить молоко", .renewPassport: "Продлить паспорт",
                .callPlumber: "Позвонить сантехнику насчет протекающего крана на кухне",
                .packGymBag: "Собрать сумку в спортзал", .dentist: "Прием у стоматолога",
                .libraryBooks: "Вернуть книги в библиотеку", .waterPlants: "Полить цветы",
            ]
            taskLocations = [.renewPassport: "Паспортный стол", .libraryBooks: "Библиотека"]
            labels = [.errands: "Дела в городе", .phone: "Звонки", .waiting: "Жду ответа от других"]
            places = [
                .postOffice: ("Почта", "ул. Примерная, 1, г. Образцовск"),
                .gym: ("Спортзал", "пр. Образцовый, 5, г. Образцовск"),
                .office: ("Офис", "ул. Условная, 10, г. Образцовск"),
                .oldFlat: ("Старая квартира", "пер. Вымышленный, 7, г. Образцовск"),
            ]
            placeSearch = [
                ("Почта", "ул. Примерная, 1, г. Образцовск"),
                ("Почта на Рыночной площади", "Рыночная пл., 3, г. Образцовск"),
                ("Постамат", "ул. Примерная, 12, г. Образцовск"),
                ("Хозяйственный магазин", "пр. Образцовый, 20, г. Образцовск"),
                ("Садовый центр", "ул. Условная, 8, г. Образцовск"),
            ]
        case .turkish:
            visit = "Caschys Blog’u ziyaret et"
            read = "Caschys Blog’da bir makale oku"
            google = "Caschys Blog’u Google’da tercih edilen kaynak olarak ekle"
            social = "Caschys Blog’u sosyal medyada takip et"
            review = "Bir sonraki alışverişten önce bir inceleme oku"
            rss = "Caschys Blog’u RSS okuyucuma ekle"
            latestArticles = "Son makaleler"
            chooseSource = "Kaynak seç"
            reviews = "İncelemeler"
            rssFeed = "RSS beslemesi"
            home = "Ev"
            tasks = [
                .buyMilk: "Süt al", .renewPassport: "Pasaportu yenile",
                .callPlumber: "Damlayan mutfak musluğu için tesisatçıyı ara", .packGymBag: "Spor çantasını hazırla",
                .dentist: "Diş hekimi randevusu", .libraryBooks: "Kitapları kütüphaneye iade et",
                .waterPlants: "Bitkileri sula",
            ]
            taskLocations = [.renewPassport: "Pasaport şubesi", .libraryBooks: "Kütüphane"]
            labels = [.errands: "Dış işler", .phone: "Telefon", .waiting: "Başkalarından yanıt bekleniyor"]
            places = [
                .postOffice: ("Postane", "Örnek Sokak No: 1, Örnekşehir"),
                .gym: ("Spor salonu", "Numune Caddesi No: 5, Örnekşehir"),
                .office: ("Ofis", "Varsayım Yolu No: 10, Örnekşehir"),
                .oldFlat: ("Eski daire", "Hayal Sokağı No: 7, Örnekşehir"),
            ]
            placeSearch = [
                ("Postane", "Örnek Sokak No: 1, Örnekşehir"),
                ("Pazar Meydanı Postanesi", "Pazar Meydanı No: 3, Örnekşehir"),
                ("Kargo dolabı", "Örnek Sokak No: 12, Örnekşehir"),
                ("Nalbur", "Numune Caddesi No: 20, Örnekşehir"),
                ("Bahçe merkezi", "Varsayım Yolu No: 8, Örnekşehir"),
            ]
        case .dutch:
            visit = "Caschys Blog bezoeken"
            read = "Een artikel op Caschys Blog lezen"
            google = "Caschys Blog als voorkeursbron toevoegen in Google"
            social = "Caschys Blog volgen op sociale media"
            review = "Een review lezen voor mijn volgende aankoop"
            rss = "Caschys Blog toevoegen aan mijn RSS-lezer"
            latestArticles = "Nieuwste artikelen"
            chooseSource = "Kies bron"
            reviews = "Reviews"
            rssFeed = "RSS-feed"
            home = "Thuis"
            tasks = [
                .buyMilk: "Melk kopen", .renewPassport: "Paspoort verlengen",
                .callPlumber: "Loodgieter bellen over de lekkende keukenkraan", .packGymBag: "Sporttas inpakken",
                .dentist: "Afspraak bij de tandarts", .libraryBooks: "Boeken terugbrengen naar de bibliotheek",
                .waterPlants: "Planten water geven",
            ]
            taskLocations = [.renewPassport: "Gemeentehuis", .libraryBooks: "Bibliotheek"]
            labels = [.errands: "Boodschappen", .phone: "Bellen", .waiting: "Wachten op anderen"]
            places = [
                .postOffice: ("Postkantoor", "Voorbeeldstraat 1, Voorbeeldstad"),
                .gym: ("Sportschool", "Proeflaan 5, Voorbeeldstad"),
                .office: ("Kantoor", "Fictieweg 10, Voorbeeldstad"),
                .oldFlat: ("Oude flat", "Verzinsteeg 7, Voorbeeldstad"),
            ]
            placeSearch = [
                ("Postkantoor", "Voorbeeldstraat 1, Voorbeeldstad"),
                ("Postkantoor Marktplein", "Marktplein 3, Voorbeeldstad"),
                ("Pakketautomaat", "Voorbeeldstraat 12, Voorbeeldstad"),
                ("IJzerhandel", "Proeflaan 20, Voorbeeldstad"),
                ("Tuincentrum", "Fictieweg 8, Voorbeeldstad"),
            ]
        case .polish:
            visit = "Odwiedzić Caschys Blog"
            read = "Przeczytać artykuł na Caschys Blog"
            google = "Dodać Caschys Blog jako preferowane źródło w Google"
            social = "Obserwować Caschys Blog w mediach społecznościowych"
            review = "Przeczytać recenzję przed następnym zakupem"
            rss = "Dodać Caschys Blog do czytnika RSS"
            latestArticles = "Najnowsze artykuły"
            chooseSource = "Wybierz źródło"
            reviews = "Recenzje"
            rssFeed = "Kanał RSS"
            home = "Dom"
            tasks = [
                .buyMilk: "Kupić mleko", .renewPassport: "Wyrobić nowy paszport",
                .callPlumber: "Zadzwonić do hydraulika w sprawie cieknącego kranu w kuchni",
                .packGymBag: "Spakować torbę na siłownię", .dentist: "Wizyta u dentysty",
                .libraryBooks: "Oddać książki do biblioteki", .waterPlants: "Podlać kwiaty",
            ]
            taskLocations = [.renewPassport: "Biuro paszportowe", .libraryBooks: "Biblioteka"]
            labels = [.errands: "Sprawy na mieście", .phone: "Telefony", .waiting: "Czekam na odpowiedź innych"]
            places = [
                .postOffice: ("Poczta", "ul. Przykładowa 1, Wzorowo"),
                .gym: ("Siłownia", "al. Wzorcowa 5, Wzorowo"),
                .office: ("Biuro", "ul. Umowna 10, Wzorowo"),
                .oldFlat: ("Stare mieszkanie", "ul. Zmyślona 7, Wzorowo"),
            ]
            placeSearch = [
                ("Poczta", "ul. Przykładowa 1, Wzorowo"),
                ("Poczta przy Rynku", "Rynek 3, Wzorowo"),
                ("Paczkomat", "ul. Przykładowa 12, Wzorowo"),
                ("Sklep żelazny", "al. Wzorcowa 20, Wzorowo"),
                ("Centrum ogrodnicze", "ul. Umowna 8, Wzorowo"),
            ]
        }
    }
}

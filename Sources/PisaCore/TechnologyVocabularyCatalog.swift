enum TechnologyVocabularyCatalog {
    // Each row is canonical spelling | mode | aliases (separated by semicolons).
    // + derives spoken letter names. ? requires a technical cue for spoken
    // aliases with a common meaning. c requires an adjacent company/service cue.
    // ! keeps the ? or c cue requirement even when the term is listed in the
    // personal dictionary (for everyday Russian words and personal names).
    // ic also permits regular Russian case endings for that company name.
    // w requires a technical cue only for English spoken aliases; i permits
    // observed endings on a company name. h hides an entry from term candidates.
    // Flags can be combined (e.g. ic!).
    // = marks a written alias with exact case. ~ requires a personal entry.
    // Plain written terms are useful for extraction even without spoken aliases.
    static let entries = """
    # Markets, strategy and leadership
    B2B|+|бетуби;би 2 би;би два би;бэ два бэ;=Б2Б;=B2В;=В2В;=b2b
    B2C|+|битуси;битуци;би 2 си;би два си;бэ два си;би два цэ;бэ два цэ;=Б2Ц;=Б2С;=B2С;=Б2C;=В2С;=В2C;=b2c
    B2G|+|битуджи;би 2 джи;би два джи;бэ два джи;=Б2Г
    B2E|+|би ту и
    D2C|+|ди 2 си;ди два си
    B2B2C|+
    C2C|+|си 2 си
    P2P|+|пи 2 пи
    C2B|+
    G2B|+
    B2B SaaS||би ту би саас
    SaaS||саас;эс эй эй эс
    PaaS||паас;пи эй эй эс
    IaaS||иаас;ай эй эй эс
    DaaS||даас
    FaaS||фаас
    white-label|w|вайт лейбл;вайт лэйбл;вайт лейбел;уайт лейбл;white label;=white‑label;=white‐label
    private label||прайвет лейбл;прайвит лейбл
    GTM|+|гэ тэ эм
    PMF|+|пэ эм эф
    ICP|+
    TAM|+|тэ а эм
    SAM|+|эс а эм
    SOM|+|эс о эм
    CAGR|+|кагр
    QoQ||кью оу кью
    YoY||йоу вай;уай оу уай
    MoM||эм оу эм
    LTV|+|эл тэ вэ
    CAC|+|си эй си
    ROAS|+|роас
    ARR|+|эй ар ар
    MRR|+|эм ар ар
    ARPU|+|арпу
    ARPPU|+|арппу
    GMV|+|гэ эм вэ
    EBITDA||эбитда;ебитда
    EBIT|+|эбит
    EBITDAR||эбитдар
    OPEX||опекс;опэкс;=OpEx
    CAPEX||капекс;капэкс;=CapEx
    P&L||пи эн эл;пи энд эл;пи эн эль;пи энд эль;=PNL
    FCF|+
    NPV|+
    IRR|+
    DCF|+
    ROI|+|эр о ай
    COGS||когс
    KPI|+|ка пэ и;кей пи ай;кэй пи ай;ка пи ай;ки пи ай;кипиай;=КПИ;=KIPI;=KiPI;=КиПИ
    OKR|+|о кей ар;о ка эр;оу кей эр;о кей эр
    CEO|+
    CEO-1||си и оу минус один;си и о минус один;цео минус один;=CEO‑1
    CEO-2||си и оу минус два;си и о минус два;цео минус два;=CEO‑2
    CPO|+
    PO|+|пи о;=P-O;=P‑O
    PM|+
    IT|+
    HR|+|эйч эр
    HRD|+|эйч ар ди;эйч эр ди;эйч эр дэ;аш эр дэ;=HR-D
    HRBP|+|эйч ар би пи;эйч эр би пи;эйч эр бэ пэ;=HR-BP
    C&B||си энд би;си эн би;си эм би;=CNB;=CnB
    FTE|+|эф ти и;эф тэ е
    LTI|+|эл тэ и;эль тэ и
    PR
    SMM|+|эс эм эм
    GR|+|джи эр
    CTO|+
    COO|+
    CFO|+
    CMO|+
    CDO|+
    CIO|+
    CISO|+|сисо
    CHRO|+
    CRO|+
    CCO|+
    CSO|+
    CTPO|+
    VP|+
    SVP|+
    EVP|+
    C-suite||си сюит;си свит;=C‑suite
    C-level||си левел;си лэвел;=C‑level
    steering committee||стиринг комити;стиринг коммити
    QBR|+
    MBR|+
    executive summary||экзекьютив саммари;экзекьютив самэри
    IPO|+|и пэ о
    M&A||эм энд эй;эм эн эй
    NDA|+|эн дэ а
    R&D||ар энд ди;ар эн ди;эр эн дэ;=RND
    SMB|+
    SME|+
    POS|+
    KYC|+
    AML|+
    BNPL|+
    PCI DSS||пи си ай ди эс эс
    SWOT||свот
    PESTEL||пестел
    NPS|+|эн пэ эс
    CRM|+|си эр эм;цэ эр эм
    CSAT||сисат;си сэт;си эс эй ти
    CSI|+|си эс ай;цэ эс и
    CX|+|си икс;цэ икс
    CLTV|+|си эл ти ви;си эль тэ вэ
    NSM|+|эн эс эм
    UGC|+|ю джи си
    CES|+
    eNPS||иэн пи эс;иэнпиэс
    DAU||дау;ди эй ю
    WAU||дабл ю эй ю
    MAU||мау;эм эй ю
    DORA|?!|дора
    AARRR||эй эй ар ар ар
    north star metric||норс стар метрик;норт стар метрик
    go-to-market||гоу ту маркет;гоу ту маркэт;go to market
    product-market fit||продакт маркет фит;product market fit
    jobs to be done||джобс ту би дан
    design thinking||дизайн синкинг;дизайн тинкинг
    decision log||десижн лог
    product discovery||продакт дискавери
    product delivery||продакт деливери
    customer journey map||кастомер джорни мэп;кастомер джорни мап
    impact mapping||импакт мэппинг
    customer development||кастомер девелопмент
    user story||юзер стори
    use case||юз кейс
    win rate||вин рейт
    churn rate||чёрн рейт;черн рейт
    retention rate||ретеншн рейт;ретэншн рейт
    conversion rate||конвершн рейт;конвёршн рейт
    E-com|i|еком;иком;е ком;и ком;=e-com
    revenue share||ревенью шеар;ревенью шер;ревенью шэр;ревеню шер;ревеню шэр
    retail media||ритейл медиа;ритэйл медиа;ретейл медиа
    work-life balance||ворк лайф бэланс;ворк лайф баланс;уорк лайф баланс;уорк лайф бэланс;work life balance;=work‑life balance
    ЛПР||эл пэ эр;лпр
    УТП||у тэ пэ
    ЦА||цэ а
    ДЗО||дэ зэ о;де зе о
    СД||эс дэ
    ФОТ||эф о тэ
    ТЗ||тэ зэ;тэ зе
    КП|?!|ка пэ
    ЭДО||э дэ о
    КЭДО||ка э дэ о;кэдо
    ЭЦП||э цэ пэ
    УКЭП||у ка э пэ;укэп
    ДМС||дэ эм эс
    ВКС||вэ ка эс
    NRR|+|эн эр эр
    GRR|+|джи эр эр
    ROMI||роми;эр о эм ай
    CBDO|+
    TPM|+
    DevRel||деврел;дев рел;дэврел
    BizDev||биздев;биз дев
    TBD|+
    TBA|+
    ASAP|+|асап
    FYI|+
    ETA||и ти эй
    1-on-1|h|ван он ван;уан он уан;one on one;=1:1
    # Finance and investment
    IFRS|+
    GAAP|+
    WACC|+|вакк;уакк
    EPS|+
    ROE|+
    ROA|+
    ROIC|+
    ROCE|+
    EBT|+
    LBO|+
    MBO|+
    AUM|+
    NAV|+
    SPV|+
    TTM|+
    LTM|+
    YTD|+
    DSO|+
    DIO|+
    DSCR|+
    take rate||тейк рейт;тэйк рейт
    burn rate||бёрн рейт;берн рейт
    run rate||ран рейт
    cash runway||кэш ранвей;кеш ранвей
    cash flow||кэш флоу;кеш флоу
    free cash flow||фри кэш флоу;фри кеш флоу
    due diligence||дью дилидженс;дю дилидженс;дью дилиджэнс
    data room||дата рум;дэйта рум
    term sheet||терм шит;тёрм шит
    cap table||кап тейбл;кэп тейбл;кэп тэйбл
    earn-out||ёрн аут;ерн аут;earn out
    НДС||эн дэ эс
    НДФЛ||эн дэ эф эл;эн дэ эф эль
    УСН||у эс эн
    РСБУ||эр эс бэ у
    СБП||эс бэ пэ
    ЦБ||цэ бэ
    ФАС||эф а эс
    РКН||эр ка эн
    152-ФЗ||сто пятьдесят два эф зэ;152 фз;=ФЗ-152
    МСФО||эм эс эф о
    РКО||эр ка о
    ОФД||о эф дэ
    ПАО||пэ а о
    daily banking||дейли бэнкинг;дэйли бэнкинг;дейли банкинг
    # Product, analytics and working methods
    Q1|h|кью один;кью 1;=q1
    Q2|h|кью два;кью 2;=q2
    Q3|h|кью три;кью 3;=q3
    Q4|h|кью четыре;кью 4;=q4
    roadmap|h|роудмап;роадмап
    challenge|h|челлендж
    MVP|+|эм вэ пэ
    MLP|+
    MMP|+
    PRD|+|пэ эр дэ;пи эр ди
    PDLC|+|пи ди эл си;пи ди эль си;пэ дэ эл си
    BRD|+|бэ эр дэ
    FRD|+
    RFC|+
    ADR|+
    RACI||раси;рэйси;рэйсай
    RICE|?!|райс
    JTBD|+|джей ти би ди
    CJM|+|си джи эм;си джей эм
    UX|+|ю икс;юэкс
    UI|+|ю ай
    UI/UX||ю ай ю икс;ю ай и ю икс;=UI / UX
    HADI|?!|хади
    FMEA|+
    QA|+|ку а
    UAT|+
    feature flag||фича флаг;фиче флаг;фичер флаг
    feature toggle||фича тогл;фича тоггл;фичер тогл;фичер тоггл
    change request||чейндж реквест;чендж реквест
    peer review||пир ревью;пиэр ревью
    code review||код ревью
    acceptance criteria||аксептанс критерии;аксептанс критерья;эксептанс крайтирия
    backlog refinement||бэклог рефайнмент;беклог рефайнмент;бэклог рифайнмент
    product ownership||продакт оунершип;продакт оунэршип
    AOV|+
    CTR|+
    CPC|+
    CPM|+
    CPA|+
    CUPED||кьюпед;кьюпэд
    time to value||тайм ту вэлью;тайм ту велью
    sprint planning||спринт пленнинг;спринт планнинг;спринт плэннинг
    story points||стори поинты;стори пойнты;стори пойнтс;стори поинтс
    incident review||инцидент ревью;инсидент ревью
    A/B||эй би;=А/Б
    A/B-тест||эй би тест;а бе тест;=А/Б-тест;=A/B test;=AB-тест
    A/B-тестирование||эй би тестирование;=А/Б-тестирование
    CR|+|си ар;цэ эр
    end-to-end||энд ту энд;енд ту енд;end to end;=end‑to‑end;=end‐to‐end
    ЛК||эл ка;эль ка
    # Software architecture, development, interfaces and platforms
    API|+|апи;а пи ай;а пэ и;эй пи и;=АПИ
    APK|+|а пэ ка;эй пи кей
    RPS|+|эр пэ эс;ар пи эс
    SDK|+|эс дэ ка;эс де ка;эс ди ка;эс дэ кей
    IDE|+|ай ди и
    GUI|+|джи ю ай
    TUI|+
    CLI|+
    JIT|+
    AOT|+
    ECMAScript||экмаскрипт;экма скрипт
    JavaScript|i|джава скрипт;жава скрипт;=Javascript
    TypeScript|i|тайп скрипт;тайпскрипт;=Typescript
    CPython||си пайтон;си питон
    Python|i|пайтон
    Golang|i|голанг;гоуланг;го лэнг
    Go|?!|го;гоу
    Rust|?!|раст
    Swift|?!|свифт
    PHP|+|пэ ха пэ;пэ аш пэ;пи эйч пи
    Ruby|?!|руби
    Scala|?!|скала
    Dart|?!|дарт
    Lua||луа
    Java|i|джава
    Kotlin|?|котлин
    SwiftUI|i|свифт ю ай
    Objective-C||обджектив си;объектив си
    C++||си плюс плюс
    C#||си шарп
    F#||эф шарп
    .NET||дот нет;дотнэт;дотнет
    iOS|i|ай оу эс;ай ос;айос;иос;йос;=IOS
    iPadOS||айпад оу эс;айпад ос
    macOS||мак ос;мак оу эс;макось;=MacOS
    watchOS||вотч ос
    Android|?i|андроид
    Linux|i|линукс
    Ubuntu||убунту
    Debian|i|дебиан;дэбиан
    Windows||виндоус;виндовс
    iPhone|i|айфон
    iPad|i|айпад
    MacBook|i|макбук;мак бук
    App Store||апп стор;апстор;эпп стор;эпстор
    Android Auto||андроид авто;андроид ауто
    CarPlay||карплей;кар плей;карплэй
    WebAssembly||веб ассембли;вебассембли
    WASM||васм;уасм
    JVM|+
    JDK|+
    GC|+
    OOP|+|о о пэ
    SOLID|?!|солид
    DRY|?!|драй
    YAGNI||ягни
    TDD|+
    BDD|+
    DDD|+
    CQRS|+
    ORM|+
    CRUD||круд;си ар ю ди
    RPC|+|эр пэ цэ
    gRPC||джи ар пи си;джи эр пэ цэ
    REST|+|рэст
    REST API||рэст апи;рест апи
    API gateway||апи гейтвей;эй пи ай гейтвей
    API contract||апи контракт;эй пи ай контракт
    BFF|+
    OpenAPI||оупен эй пи ай;опен апи
    GraphQL||граф кью эл;граф ку эл;граф кью эль
    JSON|?!|джейсон;джей сан
    JSON Schema||джейсон схема
    XML|+|икс эм эль
    YAML||ямл;ямэль
    TOML||томл
    HTML|+|аш тэ эм эль
    CSS|+|цэ эс эс
    DOM|+
    SVG|+
    SSR|+
    CSR|+
    SPA|+
    PWA|+
    WebSocket||веб сокет;вэб сокет
    WebRTC||веб ар ти си
    WebView||вебвью;веб вью;вэбвью;вэб вью;=webview;=Webview
    viewport||вьюпорт;вью порт
    Web API||веб апи;вэб апи;веб эй пи ай;=WebAPI
    HTTP|+|аш тэ тэ пэ
    HTTPS|+|аш тэ тэ пэ эс
    HTTP/2||аш тэ тэ пэ два;эйч ти ти пи ту
    HTTP/3||аш тэ тэ пэ три
    URL|+|у эр эль
    URI|+
    CDN|+|цэ дэ эн
    DNS|+|дэ эн эс
    TCP|+|тэ цэ пэ
    UDP|+|у дэ пэ
    IP|+|ай пи
    IPv4||ай пи ви фор;ай пи версии четыре
    IPv6||ай пи ви сикс;ай пи версии шесть
    DHCP|+
    NAT|+
    CORS||корс
    TLS|+|тэ эль эс
    SSL|+
    QUIC|?!|квик;кью ю ай си
    RxJS||ар икс джей эс
    React|i|реакт;реэкт
    Vue.js||вью джей эс;вью джи эс
    Angular|i|ангуляр;энгулар
    Svelte||свелт;свэлт
    Vite|?!|вит
    Tailwind CSS||тейлвинд си эс эс
    Tailwind||тейлвинд;тэйлвинд
    Flutter|i|флаттер;флатер
    Django|i|джанго
    Flask|?!|фласк
    Laravel|i|ларавел;ларавэль
    NestJS||нест джей эс;нэст джей эс
    Gradle||градл;грэдл;грейдл
    Maven||мавен;мэйвен
    Next.js||некст джей эс;некст джи эс
    Node.js||нод джей эс;ноуд джей эс
    React Native||реакт нейтив;реэкт нэйтив
    Spring Boot||спринг бут
    Jetpack Compose||джетпак компоуз
    Xcode|i|икс код;икскод
    VS Code||ви эс код;ви эс коуд
    Visual Studio||вижуал студио
    npm|+|эн пи эм
    pnpm|+|пи эн пи эм
    Webpack||вебпак
    GitHub|i|гит хаб;гитхаб
    GitLab|i|гит лаб;гитлаб
    Bitbucket|i|битбакет;бит бакет
    GitHub Actions||гитхаб экшнс;гит хаб экшенс
    merge request||мёрдж реквест;мердж реквест
    pull request||пул реквест;пулл реквест
    draft pull request||драфт пул реквест;драфт пулл реквест
    trunk-based development||транк бейст девелопмент;trunk based development
    GitFlow||гит флоу;гитфлоу
    release train||релиз трейн;релиз трэйн
    semantic versioning||семантик версионинг
    backward compatibility||бэквард компатибилити;беквард компатибилити
    breaking change||брейкинг чейндж;брэйкинг чэйндж
    idempotency key||идемпотенси ки;айдемпотенси ки;айдемпотэнси кий
    event-driven architecture||ивент дривен аркитекчер;ивэнт дривен аркитекчер
    event sourcing||ивент сорсинг;ивэнт сорсинг
    transactional outbox||транзакшнл аутбокс;транзакшенал аутбокс
    circuit breaker||сёркит брейкер;серкит брейкер
    dependency injection||депенденси инджекшен;дипенденси инджекшн
    PDF|+|пи ди эф;пэ дэ эф
    QR|+|кью ар;ку ар
    SMS|+|эс эм эс
    Wi-Fi||вай фай;вайфай;=Wi‑Fi;=Wi‐Fi;=WiFi
    Bluetooth||блютуз;блютус;блютуф
    GPS|+|джи пи эс;жэ пэ эс
    USB|+|ю эс би;юэсби
    FPS|+|эф пи эс;эф пэ эс
    3D||три дэ;три ди;3 дэ;=3Д
    ID||!ай ди
    # Infrastructure, quality, security and operations
    CI/CD||си ай си ди;си ай и си ди;це и це де
    CD pipeline||си ди пайплайн
    E2E testing||и ту и тестинг
    smoke test||смоук тест
    load testing||лоуд тестинг;лод тестинг
    chaos engineering||кейос инжиниринг
    canary deployment||канари деплоймент;кэнери деплоймент
    blue-green deployment||блю грин деплоймент;blue green deployment
    staged rollout||стейджд роллаут;стейджд ролаут
    dead letter queue||дэд леттер кью;дед леттер кью;дед летер кью
    DLQ|+
    error budget||эррор баджет;эрор баджет
    on-call rotation||он колл ротейшен;он кол ротейшн
    distributed tracing||дистрибьютед трейсинг;дистрибутед трейсинг
    distributed lock||дистрибьютед лок;дистрибутед лок
    disaster recovery||дизастер рекавери;дизастер рикавери
    health check||хелс чек;хэлс чек
    memory leak||мемори лик;мэмори лик
    rate limit||рейт лимит;рэйт лимит
    rate limiting||рейт лимитинг;рэйт лимитинг
    race condition||рейс кондишен;рэйс кондишн
    out of memory||аут оф мемори;аут ов мемори
    garbage collector||гарбидж коллектор;гарбедж коллектор
    zero downtime||зиро даунтайм;зеро даунтайм
    service mesh||сервис меш;сёрвис меш
    system design||систем дизайн
    IaC||ай эй си
    DevOps||девопс;дев опс;=Devops
    DevSecOps||дев сек опс;девсекопс
    FinOps||фин опс;финопс
    SRE|+
    SLA|+|эс эль а
    SLI|+
    SLO|+
    MTTR|+
    MTBF|+
    MTTD|+
    RTO|+
    RPO|+
    PoC||пи оу си
    QoS||кью оу эс
    Docker|?i!|докер
    Dockerfile||докер файл
    Kubernetes|i|кубернетес;кубернетис;кубернетэс
    K8s||кей эйт эс;ка восемь эс;=K8S
    Helm||хелм;хэльм
    Terraform|i|терраформ;терра форм
    Prometheus|i|прометеус
    Grafana|i|графана
    OpenTelemetry||опен телеметри;оупен телеметри
    OTel||оу тел
    RabbitMQ||рэббит эм кью;раббит эм кью
    Kafka|i|кафка;кавка
    Apache Kafka||апачи кафка
    Envoy|?!|энвой
    Traefik|i|трефик;трэфик
    GitOps||гит опс;гитопс
    RBAC||ар бак;эр бак;ар би эй си
    ABAC||эй бак;эй би эй си
    IAM|+|аи эм
    SSO|+
    SAML||самл;эс эй эм эл
    OAuth||оу аут;о аут;оауз
    OAuth 2.0||оу аут два ноль;оауз два ноль
    OIDC|+
    WebAuthn||веб аут эн;вэб аут эн
    mTLS||эм ти эл эс
    JWT|+|джей дабл ю ти
    MFA|+|эм эф а
    2FA||два эф а;ту эф эй;два эф эй
    TOTP|+
    SAST|+
    DAST|+
    SBOM||эс бом;эс би оу эм
    SIEM||сиэм;эс ай и эм
    SOC|+
    XSS|+
    CSRF|+
    CVE|+
    CVSS|+
    WAF|+
    DDoS||дедос;ди дос;=DDOS
    GDPR|+
    SOC 2||сок два;сок 2
    zero trust||зиро траст
    VPN|+|ви пи эн;вэ пэ эн
    ИБ
    # Data, machine learning and AI
    BI|+|би ай
    CDP|+|си ди пи;цэ дэ пэ;=C D P
    DS|+|ди эс;дэ эс
    CV|+|си ви
    DWH|+
    ETL|+|етл;этл
    ELT|+
    OLTP|+
    OLAP||олап
    CDC|+
    data lake||дата лейк;дата лэйк
    data warehouse||дата вэрхаус;дэйта вэрхаус;дата веархаус
    data pipeline||дата пайплайн;дэйта пайплайн
    data lineage||дата линидж;дэйта линидж
    feature store||фича стор;фичер стор
    data mesh||дата меш;дэйта меш
    lakehouse||лейкхаус;лейк хаус
    SQL|+|эс ку эль;эс кью эл
    NoSQL||ноу сиквел;ноу эс кью эл;ноу эс ку эль
    T-SQL||ти эс кью эл
    PostgreSQL|i|постгрес кью эл;постгрес ку эль;постгре эс кью эл
    Postgres|i|постгрес
    MySQL|i|май сиквел;май эс кью эл;май эс ку эль
    SQLite|i|эс кью эл лайт;эс ку эль лайт;сиквелайт
    pgvector||пи джи вектор
    Redis|?i!|редис;рэдис
    Wiki|?i!|вики
    ClickHouse|i|кликхаус;клик хаус;=Clickhouse
    MongoDB|i|монго ди би;монгодиби
    DuckDB|i|дак ди би;дак диби
    BigQuery||биг квери;биг куэри
    Greenplum|i|гринплам;грин плам
    YDB||вай ди би;уай ди би
    Tarantool|?i!|тарантул
    Qdrant|i|кьюдрант;кудрант
    Milvus|i|милвус
    Apache Spark||апачи спарк
    Trino||трино
    Superset|i|суперсет;суперсэт
    DataLens|i|даталенс;дата ленс
    Power BI||пауэр би ай;павер би ай
    Tableau|?!|табло
    Amplitude|?i!|амплитуда;амплитьюд
    Mixpanel||микспанел;микспэнел
    AppsFlyer||аппсфлайер;апсфлаер
    Adjust|?!|аджаст;эджаст
    Airflow|i|эйрфлоу;эйр флоу
    dbt|+|ди би ти
    pandas||пандас
    NumPy||нампай
    PyTorch|i|пайторч;пай торч
    TensorFlow|i|тензорфлоу;тензор флоу
    Hugging Face||хаггинг фейс;хагинг фейс
    AI|+|эй ай
    AGI|+
    ML|+
    MLX|+
    MLOps||эм эл опс;эмэльопс;млопс
    LLMOps||эл эл эм опс
    NLP|+
    NLU|+
    NLG|+
    ASR|+
    STT|+
    TTS|+
    OCR|+
    LLM|+|эл эл эм;эль эль эм
    SLM|+
    VLM|+
    GPT|+|джи пи ти
    GPT-4||джи пи ти четыре;джи пи ти фор
    ChatGPT|i|чат джи пи ти;чат джипити
    Claude|?!|клод
    Codex|?!|кодекс
    Qwen|i|квен;куэн;квэн
    Llama|?!|лама;ллама
    Whisper|?!|виспер;уиспер
    Midjourney||миджорни;мидджорни
    Grok||грок
    OpenRouter||оупен роутер;опен роутер;опенроутер
    LlamaIndex||лама индекс;ллама индекс
    Langfuse||лэнгфьюз;лангфьюз
    LiteLLM||лайт эл эл эм
    RAG||рэг;ар эй джи
    LoRA|?!|лора;эль о эр эй
    QLoRA||кью лора
    RLHF|+
    DPO|+
    SFT|+
    MCP|+|эм цэ пэ
    ONNX||онникс;оннх
    CUDA|?!|куда;кьюда;си ю ди эй
    GPU|+|джи пи ю
    CPU|+
    TPU|+
    NPU|+
    fine-tuning||файн тюнинг;файнтьюнинг
    prompt engineering||промпт инжиниринг
    vector database||вектор дейтабейз;вектор дэйтабэйз;вектор датабейз;вэктор дэйтабэйс
    function calling||фанкшн коллинг;фанкшн колинг;фанкшен коллинг
    mixture of experts||микстур оф экспертс;миксчер оф экспертс;миксчер ов экспертс;микстчер оф экспертс
    context window||контекст виндоу
    structured output||стракчурд аутпут
    tool calling||тул коллинг;тул колинг
    model serving||модел сёрвинг;модел сервинг;модэл сёрвинг
    prompt injection||промпт инджекшен;промпт инджекшн
    data science||дата сайенс;дата сайнс;дэйта сайенс;дата саенс
    data governance||дата гавернанс;дэйта гавернанс;дата говернанс;дата гавэрнанс
    RecSys||рексис;рек сис;рэксис;рэк сис
    # Common tools and platforms
    Figma|i|фигма
    Jira|i|джира
    Confluence|i|конфлюенс;конфлуенс
    YouTrack|i|ютрек;ю трек
    JetBrains||джетбрейнс;джет брейнс
    TensorRT||тензор ар ти
    Google Cloud||гугл клауд
    AWS|+
    GCP|+
    Microsoft Azure||майкрософт ажур;майкрософт эжур
    OpenSearch|i|оупен сёрч;опен серч
    Elasticsearch|i|эластиксёрч;эластик серч
    Kibana|i|кибана
    Sentry|i|сентри;сэнтри
    Keycloak|i|киклоак;ки клоук
    TeamCity|i|тимсити;тим сити
    Mattermost|i|маттермост;мэттермост
    Jenkins|i|дженкинс
    Nginx|i|энджинкс;энжинкс
    Ansible|i|ансибл;энсибл
    Argo CD||арго си ди;арго цэ дэ
    Playwright|i|плейрайт;плэйрайт
    FastAPI|i|фаст апи;фаст эй пи ай
    Pydantic|i|пайдантик;пидантик
    Supabase|i|супабейз;супабэйз
    Vercel|i|версел;вёрсел
    vLLM||ви эл эл эм;вэ эл эл эм
    Ollama|i|оллама;олама
    LangChain|i|лэнгчейн;лангчейн
    Claude Code||клод код;клауд код
    Gemini|?!|джемини;гемини
    Cursor|?i!|курсор
    GitHub Copilot||гитхаб копайлот;гит хаб копайлот
    Copilot||копайлот;копилот
    Linear|?i!|линеар;линиар
    Obsidian|?i!|обсидиан
    Postman|i|постман;постмэн
    Swagger|i|сваггер;свагер
    Storybook||сторибук;стори бук
    Firebase|i|файрбейз;фаербейз
    n8n||эн восемь эн;эн эйт эн
    Google Meet||гугл мит
    Microsoft Teams||майкрософт тимс
    MLflow||эм эл флоу
    Metabase|i|метабейз;метабэйз
    Rocket.Chat||рокет чат
    Excel|i|эксель;эксэль;эксел
    XL|?h|икс эль
    Outlook|i|аутлук;оутлук
    Mindbox|i|майндбокс;майнд бокс
    Yandex Cloud||яндекс клауд
    YandexGPT||яндекс джи пи ти
    GigaChat||гига чат;гигачат
    GigaCode||гига код
    VK Cloud||вк клауд
    AppMetrica||апп метрика;апметрика;эпметрика
    RuStore||рустор;ру стор
    YClients|i|вай клаентс;уай клаентс;вай клиентс;вайт лайнс;вайт лайнз;=YCLIENTS
    # International technology companies and products
    Microsoft||майкрософт;микрософт
    Google||гугл;гоогл
    Apple||эппл;эпл;аппл
    Amazon||амазон;эмазон
    Alphabet|c|алфабет;альфабет
    Meta|c!|мета
    Facebook||фейсбук;фэйсбук;фейс бук
    Instagram||инстаграм;инстаграмм
    WhatsApp|i|вотсап;ватсап;вацап;уотсап;вотс апп
    Telegram|i|телеграм
    TikTok||тикток;тик ток
    YouTube|i|ютуб;ю туб;ютьюб;ю тьюб
    LinkedIn||линкедин;линкед ин;линкдин;линктин
    Reddit||реддит;реддитт
    Pinterest||пинтерест;пинтрест
    Snapchat||снэпчат;снапчат;снэп чат
    Discord|i|дискорд
    Twitch||твич
    Netflix||нетфликс;нэтфликс
    Spotify||спотифай;спотифаи
    Salesforce||сейлс форс;сэйлс форс;сейлз форс
    Oracle||оракл;оракэл
    Adobe||адоби;адобе;эдоуби
    Cisco||циско;сиско
    Intel||интел;интэл
    IBM|+|ай би эм;и бэ эм
    SAP|+|эс а пэ
    HP||эйч пи
    HPE|+
    Dell||делл;дэлл
    Lenovo||леново
    Samsung||самсунг;сэмсунг
    Huawei||хуавей;хуавэй
    Xiaomi||сяоми;шаоми;ксиаоми
    HONOR|c|хонор;онор
    OnePlus||ван плас;уан плас
    Qualcomm||квалком;куалком
    Broadcom||бродком;броудком
    MediaTek||медиатек;медиа тек
    ASML|+
    TSMC|+|ти эс эм си
    ASUS||асус;эйсус
    Acer||эйсер;асер
    AMD|+
    NVIDIA||энвидиа;энвидия;нвидиа
    Arm|c!|арм;=ARM
    Alibaba||алибаба
    AliExpress||алиэкспресс;али экспресс
    Tencent||тенсент;тэнсент
    Baidu||байду
    ByteDance||байт дэнс;байт денс;байтдэнс
    Sony|c!|сони
    Nintendo||нинтендо
    Ubisoft||юбисофт;убисофт
    Epic Games||эпик геймс;эпик гэймс
    Riot Games||райот геймс;райот гэймс
    PayPal||пэйпал;пейпал;пэй пал
    Stripe||страйп
    Shopify||шопифай
    Wise|c!|вайз
    Revolut||револют
    Block|c!|блок
    Mastercard||мастеркард;мастер кард
    Visa|c!|виза
    Zoom|c!|зум
    Slack|i|слэк;слэкк;слак
    Dropbox|i|дропбокс;дроп бокс
    Notion|i|ноушен;ноушн;ноушэн
    Atlassian||атлассиан;атлассиэн
    Asana|c|асана
    Trello|i|трелло
    Miro|c!|миро
    monday.com||мандей ком;мандэй ком
    Airtable||эйртейбл;эйр тейбл
    Canva|c!|канва;кэнва
    HubSpot||хабспот;хаб спот
    ServiceNow||сервис нау;сёрвис нау;сервисноу
    Workday||воркдей;ворк дей
    Zendesk||зендеск;зэн деск
    McKinsey||маккинзи;мак кинзи;макинзи
    Docusign||докусайн;доку сайн;=DocuSign
    Cloudflare|i|клаудфлэр;клауд флер
    Akamai||акамай
    Fastly||фастли;фэстли
    Red Hat||ред хат;рэд хэт
    SUSE||сюзе;сузе
    Canonical|c|каноникал
    VMware||ви эм вар;ви эм вээр;ви эм вэр
    HashiCorp||хашикорп;хаши корп
    DigitalOcean||диджитал оушен;диджитал оушн
    Hetzner||хетцнер;хецнер
    OVHcloud||о ви эйч клауд;о вэ аш клауд
    Datadog|i|датадог;дата дог
    Databricks|i|датабрикс;дата брикс
    Snowflake|i|сноуфлейк;сноуфлэйк;сноу флейк
    Confluent||конфлуэнт;конфлюэнт
    Elastic|c!|эластик
    Splunk||спланк;сплунк
    Fortinet||фортинет;форти нет
    Palo Alto Networks||пало альто нетворкс;пало алто нетворкс
    CrowdStrike||краудстрайк;крауд страйк
    OpenAI|i|оупен эй ай;опен эй ай;опен аи
    DeepMind||дип майнд;дипмайнд
    DeepSeek|i|дип сик;дипсик
    Anthropic|i|антропик
    Mistral AI||мистраль эй ай;мистрал эй ай
    Perplexity||перплексити;пёрплексити
    ElevenLabs||илевен лабс;элевен лабс;илевен лэбс
    Cohere||кохир;кохирэ
    # Russian technology companies and products
    Яндекс||яндекс;=Yandex
    VK||вэ ка;ви кей;=ВК
    ВКонтакте||вконтакте
    Сбер||сбер
    Сбербанк||сбербанк;сбер банк
    Т-Банк||тэ банк;=Т‑Банк;=Т‐Банк
    Тинькофф||тинькофф;=Tinkoff
    Авито||авито;=Avito
    HeadHunter|ic!|хэд хантер;хед хантер;хит хантер;=Headhunter
    Ozon|c!|озон
    Wildberries||вайлдберриз;вайлд берриз;вайлдберрис;валдберис;вайлдберис;валберис;валберриз;валбериз;вайлдбериз
    Контур|c!|контур
    Точка|c!|точка
    Мир|c!|мир
    Positive Technologies||позитив текнолоджиз;позитив технолоджис;позитив технолоджиз;=Позитив Текнолоджиз
    Лаборатория Касперского||лаборатория касперского
    Kaspersky|c|касперский
    РЕД СОФТ||рэд софт;ред софт;=РЕД Софт
    РЕД ОС||рэд ос;ред ос
    МойОфис||мойофис
    Группа Астра||группа астра;гэ ка астра
    Astra Linux||астра линукс;астра линакс
    Ростелеком||ростелеком;рос телеком;=Rostelecom
    МТС||эм тэ эс;мтс;=MTS
    МегаФон||мегафон;=MegaFon
    билайн||билайн;би лайн;=Билайн;=Beeline
    T2||тэ два;=Т2
    Naumen||наумен;=NAUMEN
    ЛАНИТ|c|ланит;=LANIT
    IBS|+|ай би эс;и бэ эс
    КРОК|c!|крок;=CROC
    1С||один эс;один цэ;=1C
    Битрикс24||битрикс двадцать четыре;битрикс 24;=Bitrix24
    СКБ Контур||эс ка бэ контур;скб контур
    ИнфоТеКС||инфотекс;инфо текс
    Код Безопасности|c!|код безопасности
    UserGate||юзергейт;юзер гейт
    F.A.C.C.T.|c!|факт
    BI.ZONE|c!|би зоун;би ай зоун
    Selectel||селектел;селектэл
    Timeweb||таймвеб;тайм веб
    Cloud.ru||клауд ру;клаудру
    Softline||софтлайн;софт лайн;гэ ка софтлайн
    АйТеко||ай теко;айтеко
    Т1||тэ один;тэ 1;=T1
    МТС Линк||мтс линк;эм тэ эс линк
    VK Tech||ви кей тек;вэ ка тек
    Циан||циан;=CIAN
    Домклик||домклик;дом клик
    Самокат|c!|самокат
    Купер|c!|купер
    СДЭК||сдэк;сдек
    2ГИС||ту гис;~два гис;~дву гис;~двух гис;~2 ги;~два гес;~два гесая;~два гиз;~2gc;~2гс;~2гес;~2гиз;~2 гис;~2 гес;~2 гесая;~2 гиз;~2 гс;~2 gc;~2gs;~2 gs;~2gс;~2гs;~2 gi;~2gi;~ту гес;~ту гиз;~!ту джи си;~!ту джи эс;~!два джи си;~!два джи эс;~два гс;~дву гес;~дву гиз;~vagis;~вагис;~твагис;~tvagis;~двагис;~dvagis;~тугис;~tugis;~!два гид;~!2 гид;~!ту гид;~!два гидро;~!2 гидро;~!ту гидро;~!2 гист;~!два гист;~!2 гидс;~!два гидс;~!2 гриз;~!два гриз;=2GIS
    Контур.Толк||контур толк
    Толк|?i!|толк
    Яндекс Телемост||яндекс телемост
    Телемост|?i!|телемост
    СалютДжаз||салют джаз
    SberJazz||сбер джаз
    Яндекс Трекер||яндекс трекер
    Яндекс Вики||яндекс вики
    Яндекс Метрика||яндекс метрика
    Яндекс Директ||яндекс директ
    Пачка|?i!|пачка
    Kaiten|i|кайтен;кайтэн
    Альфа-Банк||альфа банк;=Альфа‑Банк;=Альфабанк
    ВТБ||вэ тэ бэ;=VTB
    Газпромбанк||газпромбанк;газпром банк
    Совкомбанк||совкомбанк;совком банк
    Райффайзенбанк||райффайзенбанк;райффайзен банк
    ЮKassa||юкасса;ю касса;=ЮКасса;=YooKassa
    ЮMoney||юмани;ю мани;=ЮМани;=YooMoney
    CloudPayments||клауд пейментс;клауд пэйментс
    Яндекс Маркет||яндекс маркет
    Яндекс Лавка||яндекс лавка
    Яндекс Еда||яндекс еда
    Яндекс Go||яндекс гоу;яндекс го
    ВкусВилл||вкусвилл;вкус вилл
    Lamoda|i|ламода;=Ламода
    X5 Group||икс пять групп;икс 5 групп;=X5
    Магнит|c!|магнит
    Кинопоиск||кинопоиск;кино поиск
    Дзен|c!|дзен
    """
}

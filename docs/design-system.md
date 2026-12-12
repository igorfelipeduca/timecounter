# Design system · TimeCounter

Visual nativo do macOS com Liquid Glass: cada papel aponta para um estilo semântico do sistema, então claro/escuro, cor de destaque, contraste aumentado e "reduzir transparência" vêm de graça. Nenhum hex solto no código; o único lugar com valores é `Theme.swift`.

### Onde vai o vidro

Vidro é a camada de controles e do que flutua por cima do conteúdo, nunca o conteúdo em si:
- **Vidro:** botões, busca do popover, mini player da sidebar, botões de zoom da linha do tempo, dica do gráfico, toolbar, sidebar e inspetor (sistema), sheets (sistema).
- **Cartão (`cardFill`):** linhas que andam juntas ficam num retângulo arredondado sem vidro: os registros de cada dia, as tarefas recentes do popover e cada total (hoje, semana, mês). Entre as linhas, uma linha fina recuada até o texto. O player do topo do popover é um cartão um pouco mais forte (`bandFill`, raio 16), sem vidro por cima do vidro do popover.
- **Fundo liso:** árvore de tarefas, grade da linha do tempo e gráfico, pra leitura.
- Peças de vidro vizinhas ficam num `GlassEffectContainer`, pra se fundirem quando estão perto.
- Nada de vidro sobre vidro: um botão de vidro não vai dentro de um cartão de vidro; ele fica ao lado, no mesmo container.

## Fundamentos

### Cores (papéis → SwiftUI)

| Papel | SwiftUI | Uso |
|---|---|---|
| `text` | `.primary` | Texto principal, nomes de tarefa |
| `text-muted` | `.secondary` | Projeto abaixo da tarefa, totais secundários |
| `text-placeholder` | `.tertiary` | Texto de exemplo, estados vazios |
| `text-disabled` | `.disabled(true)` do sistema | Nada de cinza próprio |
| `surface` | fundo da janela / material do popover (sistema) | Nunca pintado à mão |
| `glass` | `.glassEffect(.regular, …)` | Busca do popover, mini player, zoom da linha do tempo, dica do gráfico |
| `card-fill` | `Theme.cardFill` = `.primary` 4,5% | Cartões de linhas: registros do dia, tarefas recentes, totais do popover |
| `band-fill` | `Theme.bandFill` = `.primary` 6% | Cartão do player no topo do popover |
| `hairline` | `Theme.hairline` = `.primary` 8% | Grade da linha do tempo, divisória do total do período |
| `share-fill` | `Theme.shareFill` = cor de destaque 50% | Barras que comparam valores dentro de um cartão, como a parte de cada IA nos tokens |
| `selected-fill` | `Theme.selectedFill` = primária 12% | A opção escolhida no seletor segmentado da toolbar |
| `button` | `.buttonStyle(.glass)` | Todo botão secundário |
| `primary` | `.buttonStyle(.glassProminent)` = vidro na cor de destaque | A ação principal de um estado vazio ou folha (Novo projeto, Abrir TimeCounter, Salvar). Na toolbar, ações são ícones em `.tint` sem vidro azul |
| `action` | `.foregroundStyle(.tint)` no ícone | Play/pausa de todo player e lista, "+", Adicionar registro e Exportar na toolbar: sempre azuis, parados ou não |
| `divider` | separador da `List` (sistema) | Entre linhas |
| `tint-selected` | seleção da `List` (sistema, cor de destaque) | Item selecionado na sidebar e nas listas |
| `running` | `.tint` | Tempo correndo e o ícone de parar da tarefa ativa |
| `focus` | anel de foco do sistema | Só pelo teclado (comportamento padrão) |
| `danger` | `.red` | Só em apagar |
| `project-*` | 12 cores do sistema: red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown | Ponto colorido do projeto. Salvo pelo nome, não por valor |

Sem sombras próprias: o vidro e o sistema já desenham as suas.

### Tipografia (estilos do macOS, multiplicados pelo zoom do app)

O SwiftUI no Mac ignora o tamanho de texto do sistema, então o app tem zoom próprio: Visualizar › Aumentar texto (⌘+ ou ⌘=), Diminuir texto (⌘−) e Tamanho normal (⌘0), de 80% a 150% em passos de 10%, guardado entre aberturas. Toda fonte usa `.zoomed(.estilo)` em vez do estilo puro, e larguras e alturas fixas usam `Zoom.size(_:)`. Vale pra janela, o menu da barra, as folhas e as preferências. O PDF exportado fica sempre em 100%. A barra de cima (Todas/Recentes, título) é do sistema e não cresce.

| Nome | SwiftUI | Uso |
|---|---|---|
| `timer` | `.system(size: Zoom.size(44), weight: .light)`, SF Rounded | Relógio do player do popover |
| `number` | `.zoomed(.title3)` ou `.zoomed(.headline)`, SF Rounded | Relógio do mini player, totais de hoje/semana/mês e total do período |
| `title` | `.zoomed(.title2)` | Nome do projeto no topo da lista de tarefas, título de relatório |
| `body` | `.zoomed(.body)` | Linhas de tarefa, campos |
| `body-strong` | `.zoomed(.body).weight(.semibold)` | Totais (horas e R$) no fim de uma lista |
| `small` | `.zoomed(.subheadline)` | Projeto abaixo da tarefa, horário dos registros |
| `caption` | `.zoomed(.caption)` | Cabeçalhos de seção do popover |

Toda duração e valor em dinheiro usa `.monospacedDigit()`, pra não tremer enquanto o segundo avança. Só os números grandes usam SF Rounded (`.fontDesign(.rounded)`); valores dentro das linhas ficam em SF Pro.

### Espaçamento (base 4)

`4` entre ícone e texto · `8` entre peças de vidro vizinhas e dentro de grupos · `12` padding das linhas do popover · `16` padding do popover, dos cartões e das seções da janela · `24` entre blocos de relatório.

### Raio

`10` totais do popover · `12` cartões de linhas (dia, tarefas recentes) · `16` player do popover e cartões de vidro · controles: padrão do sistema (cápsula).

### Larguras

Todas em 100% de zoom, multiplicadas por ele. Popover da barra de menus: 300. Editor de pasta: 320. Sidebar: 190 (mín 170, máx 240). Árvore de tarefas: 300. Registros: mín 440. Inspetor de relatório: 250 (mín 220, máx 340). Janela principal: mín 940 × 520.

### Movimento

Só o do sistema: o vidro reage ao ponteiro e se funde com os vizinhos, abrir popover, seleção, sheets. O relógio troca o número a cada segundo sem animação. Nada de pulsar, piscar ou som.

### Como escrevemos

- Inglês na fonte, com português do Brasil e espanhol no `App/Localizable.xcstrings`. Rótulos curtos, verbo no botão: "Start", "Stop", "New Project", "Export CSV". Botões e itens de menu em inglês com iniciais maiúsculas; frases com só a primeira.
- Espanhol informal (tú): "Elige", "Crea". Termos: Seguimiento, Cronología, Informes, Registros, tarea, carpeta, proyecto, Ajustes.
- Duração em listas, totais e relatórios: `3:37`, `336:53` (horas:minutos). Em frases: `45min`, `1h 25min`. O relógio correndo usa `1:25:07`.
- Dinheiro na moeda escolhida nas Preferências, formatado pelo idioma do app com a região do Mac: `R$ 1.250,00`, `$1,250.00`. Datas e horários seguem a região: `12/12` e `14:30` no Brasil, `12/12` e `2:30 PM` nos EUA.
- Estado vazio diz o que fazer: "Nenhuma tarefa ainda. Crie uma ou peça pro Claude começar."
- Quem iniciou aparece discreto, só quando foi o Claude: "via Claude" em `small`/`text-muted`.

## Regras de interação

| Peça | Hover | Pressionado | Foco (teclado) | Desabilitado | Carregando | Selecionado |
|---|---|---|---|---|---|---|
| Controles nativos (Button, Toggle, Picker, TextField, toolbar) | sistema | sistema | sistema | sistema | não se aplica | sistema |
| Linhas da `List` (sidebar, tarefas, registros) | nada (padrão do macOS) | sistema | sistema | `text-disabled` | não se aplica | `tint-selected` do sistema |
| Play redondo (`PlayCircle`) | na árvore, aparece no hover | sistema | anel do sistema | não existe | não se aplica: o timer é local e instantâneo | a tarefa contando fica com o círculo cheio e pausa |
| Botões de vidro (`.glass`, `.glassProminent`) | sistema | sistema | sistema | sistema | não se aplica: o timer é local e instantâneo | não se aplica |

Regras:
- A toolbar não cresce com o zoom, então os controles dela ficam sempre no tamanho normal: cada tela aplica `zoomedControls()` no conteúdo antes do `.toolbar`, e a janela principal usa `zoomedRoot(controls: false)`.
- Todo item de toolbar com um ícone só é um círculo de vidro próprio, de 36pt: o item esconde o vidro compartilhado (`.sharedBackgroundVisibility(.hidden)`), botões usam `toolbarCircle()` e menus, que ignoram estilo de botão, usam `toolbarMenuCircle()` no rótulo, sem a setinha. O botão da barra lateral é do app, no lugar do do sistema, pra ter a mesma forma. Os seletores segmentados da toolbar (Todas/Com tempo, período dos Relatórios, Dia/Semana da Linha do tempo) usam `ToolbarSegments`: cápsula de vidro de 36pt, como os círculos, com a mesma folga em volta de cada opção e a escolhida numa cápsula `selected-fill`. O seletor horas/R$ do painel continua o segmentado do sistema, com seleção em `.capsule`.
- Uma ação principal (`.glassProminent`) por tela. Todo o resto é botão de vidro, item de toolbar ou de menu de contexto.
- O botão de play/stop de cada tarefa aparece sempre na tarefa que está correndo; nas outras, aparece no hover. Ele também fica no menu de contexto e no atalho de teclado (espaço), pra não depender do mouse.
- Toda ação de linha também fica no menu de contexto (clique direito).
- Apagar pede confirmação só quando há tempo registrado.
- Botão só com ícone sempre tem `accessibilityLabel` e `help` (tooltip).

## Componentes

Legenda, exemplos e matriz de estados de cada peça ficam na galeria (`App/Gallery.swift`), renderizada por `TimeCounter --snapshots <pasta>` em claro e escuro. O render liga a tela por alguns segundos e captura a janela de verdade, porque o vidro só é desenhado pelo servidor de janelas.

| Peça | Onde os estados estão | Código | Status |
|---|---|---|---|
| Player (topo do popover) | Galeria › Player | `App/MenuBarView.swift` › `PlayerHeader`; `App/Components.swift` › `PlayerState`, `PlayerButton` | feito |
| Mini player (sidebar) | Galeria › Mini player | `App/Components.swift` › `MiniPlayer` | feito |
| Play redondo | Galeria › Play redondo | `App/Components.swift` › `PlayCircle` | feito |
| Tarefa com pasta | dentro de Play redondo e Linha de registro | `App/Components.swift` › `TaskLabel`, `FolderCaption` | feito |
| Árvore (projeto, pasta, tarefa) | Galeria › Árvore | `App/MainView.swift` › `TreeRow`, `TaskTreeRow` | feito |
| Linha de registro (dentro do cartão do dia; a pasta some quando repete a de cima) | Galeria › Linha de registro | `App/Components.swift` › `EntryLine` | feito |
| Cabeçalho do dia e cartão do dia | Galeria › Cabeçalho do dia | `App/Components.swift` › `DayHeader`, `EntriesList` | feito |
| Bloco da linha do tempo | Galeria › Bloco da linha do tempo | `App/TimelineScreen.swift` › `TimelineBlock` | feito |
| Linha do período (‹ • › e total) | nas pranchas 03, 04 e 09 (Rastreamento por mês) | `App/TimelineScreen.swift` › `PeriodHeader`, `PeriodTotal` | feito |
| Cor do projeto (uma fileira, ou 6 por fileira no editor de pasta) | Galeria › Cor do projeto | `App/Components.swift` › `ProjectColorPicker` | feito |
| Editor de pasta (balão na linha da pasta: nome, projeto, cor, cobrança, valor por hora; muda na hora, sem Salvar) | pranchas 07a a 07d | `App/FolderEditor.swift` › `FolderEditor` | feito |
| Seletor segmentado da toolbar (cápsula de vidro de 36pt; cada opção com a mesma folga; escolhida em `selected-fill`) | pranchas 04a, 08a, 08d, 10e | `App/ToolbarSegments.swift` › `ToolbarSegments` | feito |
| Cartão de uso de IA (cabeçalho como o do dia; uma linha por IA com modelos, barra `share-fill` e tokens; cache só no cabeçalho) | pranchas 10a a 10e | `App/AIUsageCard.swift` › `AIUsageCard` | feito |

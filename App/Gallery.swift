#if DEBUG
import SwiftData
import SwiftUI

/// Guide board for docs/design-system.md › Componentes: legend, examples and states matrix per piece.
struct ComponentGallery: View {
    @Environment(TimerStore.self) private var store
    @Query(sort: \TaskItem.createdAt) private var tasks: [TaskItem]
    @State private var color = "blue"

    var body: some View {
        let now = store.now
        let metas = tasks.first { $0.name.hasPrefix("PIN-214") }!
        let longTask = tasks.first { $0.name.hasPrefix("Corrigir filtros") }!
        let unrated = tasks.first { $0.name == "Landing page" }!
        let running = store.running!
        let finishedManual = metas.entryList.first { $0.end != nil && $0.source == .manual }!
        let finishedClaude = longTask.entryList.first { $0.end != nil }!
        let unratedEntry = unrated.entryList.first!
        let pausedAt = Calendar.current.date(bySettingHour: 14, minute: 32, second: 0, of: now)!

        VStack(alignment: .leading, spacing: 36) {
            Text("TimeCounter · Componentes")
                .font(.zoomed(.largeTitle).weight(.semibold))

            GallerySection(
                name: "Player",
                rule: "Topo do popover, numa faixa própria. Play/pausa e relógio grandes, a tarefa com a pasta em cima, início e fim, e o que está acontecendo. Parado, mostra o último registro e o play continua essa tarefa. \"Pausei\" é a pausa automática, não você."
            ) {
                StateGrid(columns: ["Contando · via Claude", "Parado", "Pausado sozinho", "Sem tarefas"], cellWidth: 300) {
                    PlayerHeader(state: PlayerState(entry: running, status: .running(viaClaude: true)), now: now)
                    PlayerHeader(state: PlayerState(entry: finishedManual, status: .stopped), now: now)
                    PlayerHeader(state: PlayerState(entry: finishedClaude, status: .paused(at: pausedAt, idleMinutes: 10)), now: now)
                    PlayerHeader(state: PlayerState(entry: nil, status: .empty), now: now)
                }
            }

            GallerySection(
                name: "Mini player",
                rule: "Pé da barra lateral da janela. O mesmo player, pequeno, em vidro."
            ) {
                StateGrid(columns: ["Contando", "Parado", "Sem tarefas"], cellWidth: 200) {
                    MiniPlayer(preview: PlayerState(entry: running, status: .running(viaClaude: true)))
                    MiniPlayer(preview: PlayerState(entry: finishedManual, status: .stopped))
                    MiniPlayer(preview: PlayerState(entry: nil, status: .empty))
                }
            }

            GallerySection(
                name: "Play redondo",
                rule: "Listas de tarefas: popover e árvore. Círculo tingido com o play na cor de destaque; a tarefa contando fica com o círculo cheio e pausa. Na árvore só aparece no hover e na que está contando."
            ) {
                StateGrid(columns: ["Parado", "Contando", "Na árvore · hover", "Na árvore · contando"], cellWidth: 220) {
                    HStack { PlayCircle(isRunning: false) {}; TaskLabel(task: metas) }
                    HStack { PlayCircle(isRunning: true) {}; TaskLabel(task: running.task) }
                    TaskTreeRow(task: metas, now: now, previewHover: true)
                    TaskTreeRow(task: running.task!, now: now)
                }
                NotApplicable(items: [
                    "Pressionado e foco: os do sistema",
                    "Desabilitado, carregando, selecionado: não existem (a seleção é da linha da lista)",
                ])
            }

            GallerySection(
                name: "Árvore",
                rule: "Rastreamento: projeto › pasta › tarefa, cada um com o total. Pasta e projeto com o ícone na cor do projeto. Nome longo corta em uma linha com o nome inteiro no hover."
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    TreeRow(systemImage: "folder.fill", color: .blue, name: "Pinecrest", total: 1_212_780, isProject: true)
                    TreeRow(systemImage: "folder.fill", color: .blue, name: "Agosto - Setembro de 2026", total: 467_700)
                    TaskTreeRow(task: longTask, now: now)
                }
                .frame(width: 300)
            }

            GallerySection(
                name: "Linha de registro",
                rule: "Conteúdo, sem vidro, dentro do cartão do dia. Fim sobre início, a barra na cor do projeto, a pasta sobre a tarefa, o valor e a duração. A pasta some quando repete a do registro de cima. ✦ marca o que o Claude contou. O registro contando diz \"agora\" e mostra o relógio na cor de destaque. Sem R$/hora, sem valor."
            ) {
                StateGrid(columns: ["Manual", "via Claude", "Contando", "Sem R$/hora", "Mesma pasta de cima"], cellWidth: 380) {
                    EntryLine(entry: finishedManual, now: now).background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
                    EntryLine(entry: finishedClaude, now: now).background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
                    EntryLine(entry: running, now: now).background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
                    EntryLine(entry: unratedEntry, now: now).background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
                    EntryLine(entry: finishedManual, now: now, showsFolder: false).background(Theme.cardFill, in: .rect(cornerRadius: Theme.rowRadius + 2))
                }
            }

            GallerySection(
                name: "Cabeçalho do dia",
                rule: "Fica acima do cartão do dia e fixo no topo ao rolar. Dia da semana em semibold, data, valor e horas em cinza."
            ) {
                DayHeader(day: now, amount: 289.91, seconds: 13_020)
                    .frame(width: 520)
            }

            GallerySection(
                name: "Bloco da linha do tempo",
                rule: "Um registro na grade, na cor do projeto. O nome só aparece se couber; a pasta, se couber mais uma linha. Hover mostra tudo; clique abre os detalhes."
            ) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach([10.0, 22, 60], id: \.self) { height in
                        TimelineBlock(entry: finishedManual, now: now, height: height, isSelected: .constant(false), onEdit: {}, onDelete: {})
                            .frame(width: 140, height: height)
                    }
                }
            }

            HStack(alignment: .top, spacing: 48) {
                GallerySection(
                    name: "Cor do projeto",
                    rule: "Editor de projeto. As 12 cores do sistema, salvas pelo nome."
                ) {
                    ProjectColorPicker(selection: $color)
                }
                GallerySection(
                    name: "Aviso do app",
                    rule: "Problema do app inteiro, no topo da tela: o que falhou e o botão que resolve."
                ) {
                    ProblemBanner(title: "O Claude não consegue falar com o TimeCounter", detail: "Address already in use", actionTitle: "Tentar de novo") {}
                        .frame(width: 420)
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct GallerySection<Content: View>: View {
    let name: String
    let rule: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.zoomed(.title3).weight(.semibold))
                Text(rule).font(.zoomed(.subheadline)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 220, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) { content }
        }
    }
}

private struct StateGrid<Content: View>: View {
    let columns: [String]
    var cellWidth: CGFloat = 200
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                ForEach(columns, id: \.self) { title in
                    Text(title).font(.zoomed(.caption)).foregroundStyle(.secondary).frame(width: cellWidth + 16, alignment: .leading)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                Group(subviews: content) { cells in
                    ForEach(cells) { cell in
                        cell
                            .frame(width: cellWidth, alignment: .leading)
                            .padding(8)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                    }
                }
            }
        }
    }
}

private struct NotApplicable: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items, id: \.self) { Text($0) }
        }
        .font(.zoomed(.caption))
        .foregroundStyle(.secondary)
    }
}
#endif

# TimeCounter para Windows

## Objetivo

Trazer o TimeCounter ao Windows com a mesma organização visual, interações e recursos do original para macOS. O cronômetro deve continuar funcionando com o painel fechado e consumir pouco em segundo plano.

## Organização do fork

O desenvolvimento acontece na branch `windows`, dentro de `windows/`, preservando o aplicativo Swift e sua compilação. A versão Windows deve funcionar de forma independente e poder ser proposta ao projeto original por pull request. Publicação e envio ao projeto original são etapas separadas.

## Arquitetura aprovada

- Rust mantém o cronômetro, as regras de negócio, a persistência, os atalhos e o ícone na área de notificação. A contagem usa os horários registrados e independe do ciclo de renderização.
- Tauri 2 gerencia as janelas e a comunicação entre o aplicativo nativo e a interface. O painel abre junto à bandeja. Fechar a última janela libera a WebView e mantém o processo Rust. Sair encerra o aplicativo.
- Svelte e TypeScript compõem a interface com CSS e o WebView2 do Windows. A distribuição dispensa C#, .NET, Electron e um servidor de desenvolvimento.
- SQLite armazena os dados localmente. O aplicativo deve recuperar o estado ao reabrir o painel e preservar o histórico entre execuções.

## Experiência

Usar o [design system](design-system.md) e as [capturas originais](screenshots/) como referências. Reproduzir a hierarquia visual, espaçamentos, tipografia com fontes compatíveis, cores, cantos, transparências e animações. Manter o vidro nos controles e superfícies flutuantes, com fundos legíveis para dados. Respeitar temas claro e escuro, escala da tela, teclado e preferências de acessibilidade.

Validar o painel da bandeja, a árvore de tarefas, o registro e a edição de tempo, a linha do tempo, os relatórios e gráficos, as configurações e os demais fluxos do original. Registrar a cobertura e qualquer diferença entre plataformas.

## Entrega e validação

Distribuir um ZIP portátil para Windows x64 com `TimeCounter.exe` na raiz. Extrair e abrir o executável deve bastar em um sistema com WebView2. Documentar os pré-requisitos, onde ficam os dados, como compilar, executar, atualizar e sair.

Verificar o pacote extraído em uma pasta limpa, com dados descartáveis. Conferir persistência, instância única, reabertura, encerramento, consumo em repouso com e sem painel e fidelidade das telas em ambos os temas. Registrar resultados medidos e limitações.


## Decisões e execução neste fork

- A proposta aprovada está preservada no início deste documento; esta seção registra decisões e resultados posteriores.
- O trabalho usa a branch `windows` e fica isolado em `windows/`. O app Swift/macOS não foi tocado. Dependências de projeto foram instaladas pelos registries oficiais npm e Cargo, com lockfiles locais e sem instalações globais.
- A interface usa Rust, Tauri 2, Svelte 5, TypeScript, Vite e SQLite. Rastreamento segue a composição de três colunas, com filtro All/With Time, mês e totais, árvore colorida expansível, player e registros agrupados por dia com horários, valores e menus acessíveis.
- Um cálculo de intervalos locais deriva os totais de tarefas, pastas, projetos, entradas e player a partir dos mesmos registros e do mesmo instante. Os períodos usam o fuso local; entradas que cruzam meia-noite são recortadas por dia nos relatórios. Hoje, semana e mês do popover usam a mesma referência temporal e mostram duração e valor.
- O popover escuro usa superfície grafite azulada e texto com contraste legível. Toolbar, filtros, seletores, botões e ícones têm estados escuros próprios. As capturas também cobrem tema claro.
- As traduções de inglês, português brasileiro e espanhol incluem controles secundários, formatos de duração, moeda e data. Hooks e MCP do Claude continuam opt-in e só podem ser gravados em perfil temporário durante QA; nenhuma configuração real de agente foi alterada.

## Matriz de cobertura

| Área | Estado Windows | Evidência e validação |
|---|---|---|
| Rastreamento e árvore | Implementados | Fixtures descartáveis com três projetos, pastas coloridas, várias tarefas, registros em dias diferentes, um timer ativo e filtro All/With Time. Durações e valores da árvore conferem com o fluxo de entradas. |
| Totais e períodos | Implementados | Um instante de referência alimenta tarefa, pasta, projeto, entrada ativa e player. Popover mostra hoje, semana e mês em fuso local; fixture cruza meia-noite e semana. A captura registra os totais não nulos e valores em BRL. |
| Projetos, pastas e tarefas | CRUD implementado | Criar, editar e apagar; cores, caminho vinculado, faturável, taxa e substituições. Editor de pasta já exercitado pela rota de QA. |
| Registros | CRUD implementado | Criar, editar e apagar registros; botões de início/parada e menus por linha persistem no SQLite. O evento Espaço no teste WebView2 pausou, retomou e pausou novamente o timer. |
| Painel da bandeja | Implementado | Popover Svelte com timer da sessão ativa, busca, tarefas recentes e totais do dia, semana e mês. Rotas isoladas mostram tema claro e escuro; o clique físico no ícone não foi automatizado. |
| Linha do tempo | Implementada e exercitada | Semanal segue Reports (segunda–domingo), abre próximo ao horário de trabalho, com dia atual e resumo destacados, zoom vertical 80/100/150%, entradas simultâneas em faixas e cabeçalho alinhado; capturas em `windows/evidence/qa-light/timeline-pt-BR*.png`. |
| Listas e cálculo ao vivo | Exercitados sob carga | SQLite retorna somente o período pedido; Tracking virtualiza linhas fora da viewport mantendo totais, filtro/busca, edição e rolagem; relatórios agrupam por data em uma passagem. Captura fixture de mês com 3.000 registros em `windows/evidence/qa-light/tracking-dense-3000.png`. |
| Relatórios | Implementados | Gráfico temporal empilhado por projeto, datas por dia, inspetor hierárquico, alternância horas/valores, resumo, barras de uso de IA e registros diários. Período semanal inclui vários projetos e dias. Exportações CSV e PDF já exercitadas; PDF gerado pelo WebView2 via `PrintToPdf` ([arquivo](../windows/evidence/reports-export.pdf), 112.204 bytes). |
| Ajustes e idiomas | Implementados | Tema, idioma, moeda, pausa, zoom, contraste e transparência persistem. Textos dos controles e datas aparecem em pt-BR nas capturas. |
| Atalhos | Exercitados no WebView2 QA | Eventos de teclado reais no DOM confirmaram Ctrl+0 (zoom persistido) e Espaço (pausar, retomar e pausar com a entrada finalizada no SQLite). Captura do painel após os eventos em perfil temporário. |
| CLI/MCP | Exercitados | Binário CLI real e protocolo MCP stdio responderam a `initialize`, `tools/list`, `list_projects` e `report_usage` com fixtures. |
| Usage, hooks e importação | Exercitados anteriormente | Fixtures JSONL atualizaram tokens; hooks Claude `UserPromptSubmit` e `Stop` testados em perfil temporário. Importação Timemator foi exercitada com banco sintético. A integração opt-in não alterou arquivos reais. |

## Build, pacote e evidências

- `npm run check`: zero erros e avisos Svelte. `npm run build`: Vite compilou 119 módulos; bundle JavaScript de 100,69 kB e CSS de 44,15 kB. Esse bundle foi usado pelo app Tauri e pelas capturas QA.
- `cargo build --release --bins` concluiu; `scripts/package-portable.ps1` gerou o ZIP com `TimeCounter.exe` e `TimeCounterCLI.exe` diretamente na raiz. O SHA-256 do ZIP (5.517.598 bytes) é `424F29B611E703B4E7EC1F23330363092D2894AF6ECE87400E590DAD1F6CF157`.
- Capturas de Reports, Tracking e popover foram obtidas com `CoreWebView2.CapturePreview` no binário QA, bundle Vite de produção e perfis SQLite temporários, sem controlar desktop ou navegador pessoal: [relatórios claros](../windows/evidence/qa-light/reports-pt-BR.png), [relatórios escuros](../windows/evidence/qa-dark/reports-pt-BR.png), [rastreamento claro](../windows/evidence/qa-light/tracking-pt-BR.png), [rastreamento escuro](../windows/evidence/qa-dark/tracking-pt-BR.png), [popover claro](../windows/evidence/qa-light/popover-pt-BR.png) e [popover escuro](../windows/evidence/qa-dark/popover-pt-BR.png). As fixtures incluem os mesmos três projetos e registros semanais.
- O ZIP recém-extraído foi exercitado em perfil descartável: CLI criou projeto, iniciou/consultou/parou timer, e SQLite confirmou 1 projeto e 1 registro finalizado. MCP stdio real respondeu a `initialize`, `tools/list`, `list_projects` e `report_usage`. O ciclo de vida já validado para o ZIP extraído permanece sem mudança no backend: WM_CLOSE ao HWND do app de teste encerrou a WebView e manteve timer/tray; reabertura recriou o painel; saída terminou sem processos descendentes. Evidência anterior: [ciclo de vida](../windows/evidence/lifecycle-results.md).
- O ZIP requer WebView2 Runtime já presente no Windows. Sem instalador, publicação, push, PR ou issue.

## Pendências concretas

- A abertura pela janela nativa da bandeja e o diálogo de impressão do sistema não foram acionados por clique físico, conforme a restrição de não controlar desktop; os caminhos nativos foram validados por execução isolada e API WebView2.
- A aparência usa fontes e controles nativos do Windows e ainda pode diferir da tipografia e de alguns detalhes do macOS.

## Revisao do pacote e QA focado

- ZIP de distribuicao corrigido: [TimeCounter-portable.zip](../windows/release/TimeCounter-portable.zip), SHA-256 `A57D60DD949BF085C9E0BF7A7285A44FB93C7444DF4761C48314AA97410D47E0`; ambos executaveis ficam na raiz. O ZIP medido C93 foi preservado separadamente em [TimeCounter-portable-C93-measured.zip](../windows/evidence/TimeCounter-portable-C93-measured.zip).
- Corrigi os botoes de acoes das entradas para reticencias SVG, com nome acessivel traduzido. A busca reinicia a janela virtualizada no topo; nao encontrei outros literais `???` na regiao de Tracking.
- QA WebView2 isolado com 3.000 entradas densas mais 27 registros do fixture (3.027 no mes). Rolagem top/meio/fim/top e retorno ao meio visitou todas as 3.027 linhas em 361 passos, com IDs contiguos e horarios confirmados no SQLite; no meio, o menu abriu o editor do ID 939 e a mudanca de horario persistiu nesse registro. A busca localizou `Offscreen search target`, que nao estava montado na janela central. Captura e resultado: [lista rolada](../windows/evidence/qa-light/tracking-dense-scroll-mid.png), [prova SQLite](../windows/evidence/qa-light/tracking-dense-scroll-verification.json).
- O procedimento reproduzivel usa `windows/scripts/capture-qa.ps1 -Page Tracking -Theme light -Name tracking-dense-scroll-mid.png -DenseMonthEntries 3000 -DenseScrollQa` e dados descartaveis. Nao houve novo benchmark de memoria/CPU: as tres amostras de cada carga pertencem ao ZIP C93 e ficam claramente identificadas em [performance-C93-measured.md](../windows/evidence/performance-C93-measured.md) e [seu JSON](../windows/evidence/performance-C93-measured.json).
- `npm run check` ficou sem erros/avisos; build Vite e `cargo build --release --bins` concluidos. ZIP extraido e CLI smoke testado em perfil temporario: [log](../windows/evidence/package-qa-current.log).

## Correcao de abertura e barra integrada

- Causa confirmada no codigo do ZIP A57D60DD: `usage_scan` era chamado de forma sincrona dentro de `setup`, antes do laco de eventos, e lia cada JSONL inteiro com `fs::read` mesmo quando o offset ja estava no fim; o mesmo trabalho voltava a cada 120 s. Com 6,6 GB de logs isso bloqueava a thread principal, deixava a janela preta/sem resposta e impedia a primeira tela util. Em logs sinteticos de 1 GiB o A57D60DD levou 17,8 s (35,3 s em outra amostra) ate a primeira tela util e releu ~1,15 GB no reinicio; sem logs ficou em ~0,9 s. Medicoes em [startup-compare.json](../windows/evidence/startup-compare.json) e [startup-baseline-check.json](../windows/evidence/startup-baseline-check.json).
- A leitura agora roda em segundo plano 1,2 s depois da janela, com `seek`/leitura incremental de no maximo 16 MiB por arquivo e 32 MiB por passagem, estado persistido por caminho (offset, tamanho, mtime e assinatura), reinicio seguro em arquivo truncado/rotacionado e deduplicacao por `usage_seen`. Se a passagem termina no limite, a proxima continua de onde parou; abrir o painel solicita uma passagem sem bloquear. O mutex/evento de instancia passou a incluir o perfil de dados, permitindo QA ao lado do app pessoal.
- No teste incremental de 18,8 MiB (9.000 mensagens), a primeira passagem leu ate `offset=18.808.890` e gravou 9.000 usos; a segunda passagem nao mudou offset nem contagem; um append de 2.098 bytes elevou o offset para `18.810.988` e a contagem para 9.001; a quarta passagem nao duplicou. Prova em [startup-incremental.json](../windows/evidence/startup-incremental.json).
- Com os mesmos 1 GiB, a primeira tela util do novo ZIP caiu para 1,66 s e a leitura no instante da tela foi de 35,9 MB, com o restante em segundo plano; sem logs ficou em ~0,9 s. A sonda interna de WebView2 mediu 634 ms ate a tela util, 154 ms para iniciar/parar uma tarefa real, 9,6 ms para um `snapshot` e maximize/restore confirmados: [startup-probe-final.json](../windows/evidence/startup-probe-final.json).
- A janela principal passou a usar barra personalizada sem moldura nativa: topo continuo de 40 px, icone/nome uma vez, botoes vetoriais de minimizar, maximizar/restaurar e fechar, cores dos temas claro/escuro, hover/foco, fechar vermelho no hover, area arrastavel, duplo clique para maximizar/restaurar, resize e Snap nativo; Alt+Espaco continua disponivel e o popover nao mudou. Capturas: [claro](../windows/evidence/qa-light/titlebar-light.png) e [escuro](../windows/evidence/qa-dark/titlebar-dark.png).
- O botao fechar foi acionado por UI Automation no app de teste: a janela fechou, o processo Rust continuou, a WebView caiu para zero e o timer seguiu contando; sair continua sendo pelo menu da bandeja. Prova em [close-to-tray.json](../windows/evidence/close-to-tray.json).
- ZIP portatil atual: [TimeCounter-portable.zip](../windows/release/TimeCounter-portable.zip), 5.517.401 bytes, SHA-256 `710C7BCF299284E0FBB40E0DC1ED0F126CAFA32AF12FD8977EF4345C02F8E662`, com `TimeCounter.exe` e `TimeCounterCLI.exe` na raiz; extraido em perfil descartavel, o CLI criou projeto e o app abriu. O ZIP anterior foi preservado em [TimeCounter-portable-A57D60DD.zip](../windows/evidence/TimeCounter-portable-A57D60DD.zip), SHA-256 `A57D60DD949BF085C9E0BF7A7285A44FB93C7444DF4761C48314AA97410D47E0`.
- Instrumentacao de QA (`TIMECOUTER_STARTUP_QA`, `qa_startup_report`, CDP) e dependente de build debug e nao aparece no executavel/ZIP de release. Limitacoes: o voo de Snap Layouts ao passar o mouse no botao maximizar nao existe em barra personalizada; o arraste e o resize nativos foram validados por API/QA, sem clique fisico de mouse.


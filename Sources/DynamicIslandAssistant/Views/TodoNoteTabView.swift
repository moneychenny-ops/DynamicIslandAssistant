import SwiftUI

/// 待办事项与速记便签页
struct TodoNoteTabView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        HStack(spacing: 12) {
            todoSection
            noteSection
        }
    }

    // MARK: - 左侧待办清单
    private var todoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("待办清单 (\(appState.todos.filter { !$0.isCompleted }.count))", systemImage: "checklist")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if appState.todos.contains(where: { $0.isCompleted }) {
                    Button("清已完成") {
                        appState.clearCompletedTodos()
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
                    .buttonStyle(.plain)
                }
            }

            // 输入框
            HStack(spacing: 6) {
                TextField("添加新待办，回车确认...", text: $appState.newTodoText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit {
                        submitTodo()
                    }

                Button {
                    submitTodo()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.cyan)
                }
                .buttonStyle(.plain)
            }

            // 列表
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if appState.todos.isEmpty {
                        Text("暂无待办事项，轻松一下吧 ✨")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 24)
                    } else {
                        ForEach(appState.todos) { item in
                            HStack(spacing: 7) {
                                Button {
                                    appState.toggleTodo(item)
                                } label: {
                                    Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(item.isCompleted ? .green : .white.opacity(0.55))
                                }
                                .buttonStyle(.plain)

                                Text(item.title)
                                    .font(.system(size: 11.5))
                                    .strikethrough(item.isCompleted)
                                    .foregroundStyle(item.isCompleted ? .white.opacity(0.4) : .white.opacity(0.9))
                                    .lineLimit(2)

                                Spacer(minLength: 4)

                                Button {
                                    appState.deleteTodo(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.35))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 右侧速记便签
    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("速记便签", systemImage: "square.and.pencil")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text("\(appState.quickNote.count) 字")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))

                Button {
                    appState.clipboardService.copyToPasteboard(appState.quickNote)
                    appState.showToast("已复制速记内容")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help("复制全部速记")
            }

            TextEditor(text: $appState.quickNote)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private func submitTodo() {
        appState.addTodo(appState.newTodoText)
        appState.newTodoText = ""
    }
}

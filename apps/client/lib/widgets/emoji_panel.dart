import 'package:flutter/material.dart';

/// Curated Unicode emoji grouped like common chat apps. No assets or
/// network: every platform renders them with its system emoji font.
const Map<String, List<String>> emojiCategories = <String, List<String>>{
  '笑脸': <String>[
    '😀', '😃', '😄', '😁', '😆', '😅', '🤣', '😂', '🙂', '😉', '😊', '😇',
    '🥰', '😍', '🤩', '😘', '😗', '😚', '😋', '😛', '😜', '🤪', '😝', '🤑',
    '🤗', '🤭', '🤫', '🤔', '🤐', '🤨', '😐', '😑', '😶', '😏', '😒', '🙄',
    '😬', '😌', '😔', '😪', '🤤', '😴', '😷', '🤒', '🤕', '🤢', '🤮', '🥵',
    '🥶', '🥴', '😵', '🤯', '🤠', '🥳', '😎', '🤓', '🧐', '😕', '😟', '🙁',
    '😮', '😯', '😲', '😳', '🥺', '😦', '😧', '😨', '😰', '😥', '😢', '😭',
    '😱', '😖', '😣', '😞', '😓', '😩', '😫', '🥱', '😤', '😡', '😠', '🤬',
  ],
  '手势': <String>[
    '👍', '👎', '👌', '✌️', '🤞', '🤟', '🤘', '🤙', '👈', '👉', '👆', '👇',
    '☝️', '✋', '🤚', '🖐️', '🖖', '👋', '👏', '🙌', '👐', '🤲', '🤝', '🙏',
    '✍️', '💪', '🫶', '🫡', '🫰', '👊', '✊', '🤛', '🤜',
  ],
  '爱心': <String>[
    '❤️', '🧡', '💛', '💚', '💙', '💜', '🖤', '🤍', '🤎', '💔', '❣️', '💕',
    '💞', '💓', '💗', '💖', '💘', '💝', '💯', '💢', '💥', '💫', '💦', '💨',
  ],
  '动物': <String>[
    '🐶', '🐱', '🐭', '🐹', '🐰', '🦊', '🐻', '🐼', '🐨', '🐯', '🦁', '🐮',
    '🐷', '🐸', '🐵', '🙈', '🙉', '🙊', '🐔', '🐧', '🐦', '🐤', '🦆', '🦉',
    '🐺', '🐗', '🐴', '🦄', '🐝', '🦋', '🐌', '🐞', '🐢', '🐍', '🐙', '🐳',
  ],
  '食物': <String>[
    '🍎', '🍐', '🍊', '🍋', '🍌', '🍉', '🍇', '🍓', '🍒', '🍑', '🥭', '🍍',
    '🥝', '🍅', '🥑', '🌽', '🌶️', '🍞', '🧀', '🍗', '🍖', '🍔', '🍟', '🍕',
    '🌭', '🌮', '🍜', '🍲', '🍣', '🍱', '🥟', '🍚', '🍰', '🎂', '🍦', '🍩',
    '🍪', '☕', '🍵', '🧋', '🍺', '🍻', '🥂', '🍷',
  ],
  '物品': <String>[
    '🎉', '🎊', '🎁', '🎈', '🏆', '🥇', '⚽', '🏀', '🎮', '🎧', '🎵', '🎶',
    '📱', '💻', '⌚', '📷', '💡', '📚', '✏️', '📌', '📎', '🔒', '🔑', '💰',
    '🧧', '🚗', '✈️', '🚀', '🏠', '⏰', '☀️', '🌙', '⭐', '🌈', '☔', '❄️',
    '🔥', '🌸', '🌹', '🌻', '🍀', '✅', '❌', '❓', '❗', '⚠️',
  ],
};

/// Grid of emoji with category tabs; [onSelected] inserts one emoji.
final class EmojiPanel extends StatelessWidget {
  const EmojiPanel({required this.onSelected, this.onBackspace, super.key});

  final ValueChanged<String> onSelected;
  final VoidCallback? onBackspace;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return DefaultTabController(
      length: emojiCategories.length,
      child: Container(
        height: 280,
        color: colors.surfaceContainerLow,
        child: Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    dividerColor: Colors.transparent,
                    tabs: <Widget>[
                      for (final String name in emojiCategories.keys) Tab(text: name, height: 38),
                    ],
                  ),
                ),
                if (onBackspace != null)
                  IconButton(
                    tooltip: '删除',
                    onPressed: onBackspace,
                    icon: const Icon(Icons.backspace_outlined),
                  ),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: <Widget>[
                  for (final List<String> emoji in emojiCategories.values)
                    GridView.builder(
                      padding: const EdgeInsets.all(8),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 46,
                        mainAxisSpacing: 4,
                        crossAxisSpacing: 4,
                      ),
                      itemCount: emoji.length,
                      itemBuilder: (BuildContext context, int index) => InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => onSelected(emoji[index]),
                        child: Center(
                          child: Text(emoji[index], style: const TextStyle(fontSize: 26)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// True when [text] is 1–3 emoji and nothing else; such messages render large.
bool isEmojiOnly(String text) {
  final String trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.length > 24) {
    return false;
  }
  final RegExp emoji = RegExp(
    r'^(?:[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{2190}-\u{21FF}\u{2300}-\u{23FF}][\u{FE0F}\u{200D}\u{1F3FB}-\u{1F3FF}]*){1,3}$',
    unicode: true,
  );
  return emoji.hasMatch(trimmed.replaceAll(RegExp('[\u200D\uFE0F]'), ''));
}

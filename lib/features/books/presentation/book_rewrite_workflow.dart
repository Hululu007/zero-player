enum BookRewriteWorkflow {
  custom('自定义', ''),
  polish('语言润色', '润色文字和对话。保留原有事件、人物关系、叙述视角及段落结构。'),
  plot('情节重构', '调整本章的情节推进。保留已经锁定的设定，写清行动、动机和结果。'),
  continuation('衔接前章', '依据所选前文的已采用改写和有效设定，重写本章不一致的情节，保留其余内容。');

  const BookRewriteWorkflow(this.label, this.instruction);
  final String label, instruction;
}

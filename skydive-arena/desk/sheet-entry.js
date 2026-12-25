import { createUniver, LocaleType } from '@univerjs/presets';
import { UniverSheetsCorePreset } from '@univerjs/preset-sheets-core';
import zhCN from '@univerjs/preset-sheets-core/locales/zh-CN';
import enUS from '@univerjs/preset-sheets-core/locales/en-US';
import '@univerjs/preset-sheets-core/lib/index.css';
window.createDeskSheet = (lang, model) => {
  const locale = lang === 'zh' ? LocaleType.ZH_CN : LocaleType.EN_US;
  const { univerAPI: api, univer } = createUniver({
    locale, locales: { [locale]: lang === 'zh' ? zhCN : enUS },
    presets: [UniverSheetsCorePreset({container: 'editor', footer: false, ribbonType: 'simple'})]
  });
  const book = api.createWorkbook(model);
  return { api, book, sheet: book.getActiveSheet(), dispose: () => univer.dispose() };
};

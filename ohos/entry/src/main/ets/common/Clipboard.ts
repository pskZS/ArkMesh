import { pasteboard } from '@kit.BasicServicesKit'

export function copyText(text: string): Promise<void> {
  if (text === '') {
    return Promise.resolve()
  }
  try {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text)
    return pasteboard.getSystemPasteboard().setData(data)
  } catch (err) {
    return Promise.reject(err as Error)
  }
}

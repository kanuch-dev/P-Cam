# P-Cam

แอปกล้องโปรส่วนตัวสำหรับ iPhone (iOS 27 ขึ้นไป)

## Build ผ่าน GitHub แล้วลงด้วย Sideloadly

1. สร้างรีโปใหม่บน GitHub แล้วเปิด Terminal ในโฟลเดอร์นี้

       git init -b main
       git add .
       git commit -m "P-Cam"
       git remote add origin https://github.com/ชื่อคุณ/P-Cam.git
       git push -u origin main

2. เปิดแท็บ **Actions** รอ Build IPA เสร็จ แล้วโหลด **P-Cam-ipa** ด้านล่างหน้านั้น
3. แตก zip จะได้ `P-Cam.ipa` ลากใส่ Sideloadly ใส่ Apple ID แล้วกด Start
4. บน iPhone เปิด การตั้งค่า > ความเป็นส่วนตัวและความปลอดภัย > โหมดนักพัฒนา
   และเชื่อถือ Apple ID ที่ การตั้งค่า > ทั่วไป > VPN และการจัดการอุปกรณ์

ถ้า build ไม่ผ่าน บรรทัดที่ผิดจะขึ้นในหน้าสรุปของรอบนั้น หัวข้อ Build errors

## เพิ่มฟิลเตอร์เอง

แก้ `P-Cam/Look.swift` ก๊อปหนึ่งบรรทัดใน `builtIn` แล้วเปลี่ยนตัวเลข

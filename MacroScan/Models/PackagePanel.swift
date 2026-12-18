import SwiftUI

// The package is an illustration of local print, including native abbreviations,
// column order and decimal separators. Onboarding and VoiceOver use the app language.
struct PackagePanel {
    enum Style { case plain, grid, ruled, heavy, dark, brazil, canada }
    let name: String
    let style: Style
    let subhead: [String]
    let columns: [String]
    let rows: [[String]]
    let note: String
    let rtl: Bool

    init(_ name: String, _ style: Style, _ subhead: [String], _ columns: [String],
         _ rows: [[String]], note: String = "", rtl: Bool = false) {
        self.name = name
        self.style = style
        self.subhead = subhead
        self.columns = columns
        self.rows = rows
        self.note = note
        self.rtl = rtl
    }

    static func panel(_ example: NutritionExample) -> Self {
        switch example.region {
        case "JP":
            return Self("栄養成分表示", .plain, ["（100g当たり）"], [], [
                ["熱量", "250kcal"], ["たんぱく質", "10.0g"], ["脂質", "10.0g"],
                ["炭水化物", "30.0g"], ["食塩相当量", "0.8g"]
            ])
        case "CN":
            return Self("营养成分表", .ruled, [], ["项目", "每100克", "NRV%"], [
                ["能量", "1050 千焦", "13%"], ["蛋白质", "10.0 克", "17%"], ["脂肪", "10.0 克", "17%"],
                ["碳水化合物", "30.0 克", "10%"], ["钠", "320 毫克", "16%"]
            ])
        case "TW":
            return Self("營養標示", .ruled, ["每一份量 100 公克", "本包裝含 2 份"], ["", "每份", "每100公克"], [
                ["熱量", "250 大卡", "250 大卡"], ["蛋白質", "10.0 公克", "10.0 公克"], ["脂肪", "10.0 公克", "10.0 公克"],
                ["　飽和脂肪", "2.0 公克", "2.0 公克"], ["　反式脂肪", "0 公克", "0 公克"],
                ["碳水化合物", "30.0 公克", "30.0 公克"], ["　糖", "4.0 公克", "4.0 公克"], ["鈉", "320 毫克", "320 毫克"]
            ])
        case "HK":
            return Self("營養資料 Nutrition Information", .ruled, [], ["", "每100克 Per 100 g"], [
                ["能量 Energy", "250 kcal"], ["蛋白質 Protein", "10 g"], ["總脂肪 Total fat", "10 g"],
                ["　飽和脂肪 Saturated fat", "2 g"], ["　反式脂肪 Trans fat", "0 g"],
                ["碳水化合物 Carbohydrates", "30 g"], ["　糖 Sugars", "4 g"], ["鈉 Sodium", "320 mg"]
            ])
        case "KR":
            return Self("영양정보", .dark, ["총 내용량 100 g     250 kcal"], ["총 내용량당", "1일 영양성분 기준치에 대한 비율"], [
                ["나트륨 320 mg", "16%"], ["탄수화물 30 g", "9%"], ["　당류 4 g", "4%"],
                ["지방 10 g", "19%"], ["　트랜스지방 0 g", ""], ["　포화지방 2 g", "13%"],
                ["콜레스테롤 15 mg", "5%"], ["단백질 10 g", "18%"]
            ], note: "1일 영양성분 기준치에 대한 비율(%)은 2,000 kcal 기준이므로 개인의 필요 열량에 따라 다를 수 있습니다.")
        case "IN": return india(example.language)
        case "ID":
            return Self("INFORMASI NILAI GIZI", .heavy, ["Takaran saji 100 g", "2 sajian per kemasan", "JUMLAH PER SAJIAN", "Energi Total     250 kkal"],
                        ["Energi dari Lemak 90 kkal", "% AKG*"], [
                ["Lemak Total 10 g", "15%"], ["  Lemak Jenuh 2 g", "10%"], ["Protein 10 g", "17%"],
                ["Karbohidrat Total 30 g", "9%"], ["  Gula 4 g", ""], ["Garam (Natrium) 320 mg", "21%"]
            ], note: "*Persen AKG berdasarkan kebutuhan energi 2150 kkal. Kebutuhan energi Anda mungkin lebih tinggi atau lebih rendah.")
        case "MY":
            return Self("MAKLUMAT PEMAKANAN", .grid, ["Saiz hidangan 100 g", "Bilangan hidangan setiap pek 2"],
                        ["", "Setiap 100 g", "Setiap hidangan"], [
                ["Tenaga", "250 kcal", "250 kcal"], ["Karbohidrat", "30 g", "30 g"], ["  Jumlah gula", "4 g", "4 g"],
                ["Protein", "10 g", "10 g"], ["Lemak", "10 g", "10 g"], ["Natrium", "320 mg", "320 mg"]
            ])
        case "SG":
            return Self("NUTRITION INFORMATION", .ruled, ["Servings per package 2", "Serving size 100 g"],
                        ["", "Per serving", "Per 100 g"], [
                ["Energy", "250 kcal", "250 kcal"], ["Protein", "10 g", "10 g"], ["Total fat", "10 g", "10 g"],
                ["  Saturated fat", "2 g", "2 g"], ["Carbohydrate", "30 g", "30 g"], ["  Total sugars", "4 g", "4 g"],
                ["Dietary fibre", "0 g", "0 g"], ["Sodium", "320 mg", "320 mg"]
            ])
        case "TH":
            return Self("ข้อมูลโภชนาการ", .heavy, ["กินได้ 2 ครั้ง ต่อ บรรจุภัณฑ์", "หนึ่งหน่วยบริโภค 100 กรัม", "พลังงานทั้งหมด 250 กิโลแคลอรี"],
                        ["คุณค่าทางโภชนาการต่อหนึ่งหน่วยบริโภค", "% Thai RDI*"], [
                ["ไขมันทั้งหมด 10 ก.", "15%"], ["  ไขมันอิ่มตัว 2 ก.", "10%"], ["โคเลสเตอรอล 15 มก.", "5%"],
                ["โปรตีน 10 ก.", ""], ["คาร์โบไฮเดรตทั้งหมด 30 ก.", "10%"], ["  น้ำตาลทั้งหมด 4 ก.", ""],
                ["โซเดียม 320 มก.", "16%"], ["โพแทสเซียม 100 มก.", "3%"]
            ], note: "*ร้อยละของปริมาณสารอาหารที่แนะนำให้บริโภคต่อวันสำหรับคนไทย")
        case "VN":
            return Self("THÔNG TIN DINH DƯỠNG", .grid, [], ["Thành phần", "Trong 100 ml"], [
                ["Chất đạm", "0 g"], ["Carbohydrat", "0,75 g"], ["Đường tổng số", "0,75 g"],
                ["Chất béo", "0 g"], ["Natri", "10 mg"]
            ])
        case "BD":
            return Self("পুষ্টি তথ্য", .grid, [], ["পুষ্টি উপাদান", "প্রতি ১০০ গ্রামে"], [
                ["শক্তি", "২৫০ কিলোক্যালরি"], ["প্রোটিন", "১০ গ্রাম"], ["মোট চর্বি", "১০ গ্রাম"],
                ["শর্করা", "৩০ গ্রাম"], ["চিনি", "৪ গ্রাম"], ["সোডিয়াম", "৩২০ মি.গ্রা."]
            ])
        case "PK" where example.language == "ur":
            return Self("غذائی معلومات", .grid, ["ایک خوراک 100 گرام"], ["غذائی اجزا", "فی خوراک"], [
                ["توانائی", "250 kcal"], ["کل چکنائی", "10 g"], ["کاربوہائیڈریٹس", "30 g"],
                ["  شکر", "4 g"], ["پروٹین", "10 g"], ["سوڈیم", "320 mg"]
            ], rtl: true)
        case "PK":
            return Self("Nutrition Information", .grid, ["Serving size 100 g"], ["Nutrients", "Per serving"], [
                ["Energy", "250 kcal"], ["Total fat", "10 g"], ["Carbohydrate", "30 g"], ["  Sugars", "4 g"],
                ["Protein", "10 g"], ["Sodium", "320 mg"]
            ])
        case "AU", "NZ":
            return Self("NUTRITION INFORMATION", .ruled, ["Servings per package 2", "Serving size 100 mL"],
                        ["Average quantity", "Per serving", "Per 100 mL"], [
                ["Energy", "<40 kJ", "<40 kJ"], ["Protein", "0 g", "0 g"], ["Fat, total", "0 g", "0 g"],
                ["  – saturated", "0 g", "0 g"], ["Carbohydrate", "2.3 g", "2.3 g"],
                ["  – sugars", "2.3 g", "2.3 g"], ["Sodium", "10 mg", "10 mg"]
            ])
        default: return otherPanel(example)
        }
    }

    // FSSAI's per-serve RDA column stays in place when the pack is printed
    // in a regional language. Quantities are for one 100 g serving.
    private static func india(_ language: String) -> Self {
        let words: [String]
        switch language {
        case "hi": words = ["पोषण संबंधी जानकारी","एक सर्विंग 100 ग्राम","पैक में 2 सर्विंग","पोषक तत्व","प्रति 100 ग्राम","ऊर्जा","प्रोटीन","कार्बोहाइड्रेट","कुल शर्करा","अतिरिक्त शर्करा","कुल वसा","संतृप्त वसा","ट्रांस वसा","सोडियम"]
        case "bn": words = ["পুষ্টিতথ্য","প্রতি পরিবেশন ১০০ গ্রাম","প্রতি প্যাকে ২ পরিবেশন","পুষ্টি উপাদান","প্রতি ১০০ গ্রামে","শক্তি","প্রোটিন","শর্করা","মোট চিনি","যোগ করা চিনি","মোট চর্বি","সম্পৃক্ত চর্বি","ট্রান্স ফ্যাট","সোডিয়াম"]
        case "gu": words = ["પોષણની માહિતી","એક પીરસણી ૧૦૦ ગ્રામ","પેકમાં ૨ પીરસણી","પોષક તત્ત્વો","પ્રતિ ૧૦૦ ગ્રામ","ઊર્જા","પ્રોટીન","કાર્બોહાઇડ્રેટ","કુલ ખાંડ","ઉમેરેલી ખાંડ","કુલ ચરબી","સંતૃપ્ત ચરબી","ટ્રાન્સ ફેટ","સોડિયમ"]
        case "kn": words = ["ಪೌಷ್ಟಿಕ ಮಾಹಿತಿ","ಒಂದು ಪಾಲು 100 ಗ್ರಾಂ","ಪ್ಯಾಕ್‌ನಲ್ಲಿ 2 ಪಾಲು","ಪೋಷಕಾಂಶ","100 ಗ್ರಾಂಗೆ","ಶಕ್ತಿ","ಪ್ರೋಟೀನ್","ಕಾರ್ಬೋಹೈಡ್ರೇಟ್","ಒಟ್ಟು ಸಕ್ಕರೆ","ಸೇರಿಸಿದ ಸಕ್ಕರೆ","ಒಟ್ಟು ಕೊಬ್ಬು","ಸ್ಯಾಚುರೇಟೆಡ್ ಕೊಬ್ಬು","ಟ್ರಾನ್ಸ್ ಕೊಬ್ಬು","ಸೋಡಿಯಂ"]
        case "ml": words = ["പോഷകവിവരങ്ങൾ","ഒരു സെർവിങ് 100 ഗ്രാം","പാക്കറ്റിൽ 2 സെർവിങ്","പോഷകങ്ങൾ","100 ഗ്രാമിൽ","ഊർജം","പ്രോട്ടീൻ","കാർബോഹൈഡ്രേറ്റ്","ആകെ പഞ്ചസാര","ചേർത്ത പഞ്ചസാര","ആകെ കൊഴുപ്പ്","പൂരിത കൊഴുപ്പ്","ട്രാൻസ് ഫാറ്റ്","സോഡിയം"]
        case "mr": words = ["पोषणमूल्ये","एक वाढप १०० ग्रॅम","पॅकमध्ये २ वाढपं","पोषक घटक","प्रति १०० ग्रॅम","ऊर्जा","प्रथिने","कर्बोदके","एकूण साखर","घातलेली साखर","एकूण स्निग्ध पदार्थ","संपृक्त चरबी","ट्रान्स फॅट","सोडियम"]
        case "or": words = ["ପୋଷଣ ତଥ୍ୟ","ପ୍ରତି ପରିବେଷଣ ୧୦୦ ଗ୍ରାମ","ପ୍ୟାକେଟରେ ୨ ପରିବେଷଣ","ପୋଷକ ତତ୍ତ୍ୱ","୧୦୦ ଗ୍ରାମରେ","ଶକ୍ତି","ପ୍ରୋଟିନ୍","ଶ୍ୱେତସାର","ମୋଟ ଚିନି","ମିଶାଯାଇଥିବା ଚିନି","ମୋଟ ଚର୍ବି","ସନ୍ତୃପ୍ତ ଚର୍ବି","ଟ୍ରାନ୍ସ ଫ୍ୟାଟ୍","ସୋଡିୟମ୍"]
        case "pa": words = ["ਪੋਸ਼ਣ ਦੀ ਜਾਣਕਾਰੀ","ਇੱਕ ਖੁਰਾਕ 100 ਗ੍ਰਾਮ","ਪੈਕ ਵਿੱਚ 2 ਖੁਰਾਕਾਂ","ਪੋਸ਼ਕ ਤੱਤ","ਪ੍ਰਤੀ 100 ਗ੍ਰਾਮ","ਊਰਜਾ","ਪ੍ਰੋਟੀਨ","ਕਾਰਬੋਹਾਈਡ੍ਰੇਟ","ਕੁੱਲ ਖੰਡ","ਮਿਲਾਈ ਹੋਈ ਖੰਡ","ਕੁੱਲ ਚਰਬੀ","ਸੰਤ੍ਰਿਪਤ ਚਰਬੀ","ਟ੍ਰਾਂਸ ਫੈਟ","ਸੋਡੀਅਮ"]
        case "ta": words = ["ஊட்டச்சத்து விவரம்","ஒரு பரிமாறல் 100 கிராம்","பொட்டலத்தில் 2 பரிமாறல்கள்","ஊட்டச்சத்து","100 கிராமுக்கு","ஆற்றல்","புரதம்","கார்போஹைட்ரேட்","மொத்த சர்க்கரை","சேர்த்த சர்க்கரை","மொத்த கொழுப்பு","நிறைவுற்ற கொழுப்பு","டிரான்ஸ் கொழுப்பு","சோடியம்"]
        case "te": words = ["పోషక విలువలు","ఒక సర్వింగ్ 100 గ్రాములు","ప్యాక్‌లో 2 సర్వింగులు","పోషకాలు","100 గ్రాములకు","శక్తి","ప్రొటీన్","కార్బోహైడ్రేట్లు","మొత్తం చక్కెర","కలిపిన చక్కెర","మొత్తం కొవ్వు","సంతృప్త కొవ్వు","ట్రాన్స్ ఫ్యాట్","సోడియం"]
        default: words = ["NUTRITIONAL INFORMATION","Approximate values • Serving size 100 g","Servings per pack 2","Nutrients","Per 100 g","Energy","Protein","Carbohydrate","Total sugars","Added sugars","Total fat","Saturated fat","Trans fat","Sodium"]
        }
        let amounts = ["250 kcal","10 g","30 g","4 g","2 g","10 g","2 g","0 g","320 mg"]
        let rda = ["12.5","–","–","–","4","14.9","9.1","0","16"]
        let rows = amounts.indices.map { i in
            [(3...4 ~= i || 6...7 ~= i ? "  " : "") + words[i + 5], amounts[i], rda[i]]
        }
        return Self(words[0], .grid, [words[1], words[2]], [words[3], words[4], "% RDA*"], rows,
                    note: "*% RDA / 100 g  •  2,000 kcal")
    }

    private static func otherPanel(_ example: NutritionExample) -> Self {
        switch example.region {
        case "CA":
            return Self("Nutrition Facts / Valeur nutritive", .canada,
                        ["Per 100 g / pour 100 g", "Calories   250"], ["% Daily Value*", "% valeur quotidienne*"], [
                ["Fat / Lipides 10 g", "13%"], ["  Saturated / saturés 2 g", "10%"], ["  + Trans / trans 0 g", ""],
                ["Carbohydrate / Glucides 30 g", ""], ["  Fibre / Fibres 0 g", "0%"], ["  Sugars / Sucres 4 g", "4%"],
                ["Protein / Protéines 10 g", ""], ["Cholesterol / Cholestérol 15 mg", ""], ["Sodium 320 mg", "14%"],
                ["Potassium 100 mg", "2%"], ["Calcium 40 mg", "3%"], ["Iron / Fer 1 mg", "6%"]
            ], note: "* 5% or less is a little, 15% or more is a lot\n* 5 % ou moins c’est peu, 15 % ou plus c’est beaucoup")
        case "BR":
            return Self("INFORMAÇÃO NUTRICIONAL", .brazil, ["Porções por embalagem 2", "Porção 100 g (1 unidade)"],
                        ["", "100 g", "%VD*"], [
                ["Valor energético (kcal)", "250", "13"], ["Carboidratos (g)", "30", "10"],
                ["  Açúcares totais (g)", "4", ""], ["    Açúcares adicionados (g)", "2", "4"],
                ["Proteínas (g)", "10", "20"], ["Gorduras totais (g)", "10", "15"],
                ["  Gorduras saturadas (g)", "2", "10"], ["  Gorduras trans (g)", "0", "0"],
                ["Fibras alimentares (g)", "0", "0"], ["Sódio (mg)", "320", "16"]
            ], note: "*Percentual de valores diários fornecidos pela porção.")
        case "MX":
            return Self("Declaración nutrimental", .heavy, ["Contenido energético por envase", "250 kcal (1 050 kJ)"], ["", "Por 100 g"], [
                ["Contenido energético", "250 kcal (1 050 kJ)"], ["Proteínas", "10 g"], ["Grasas totales", "10 g"],
                ["  Grasas saturadas", "2 g"], ["  Grasas trans", "0 mg"], ["Hidratos de carbono disponibles", "30 g"],
                ["  Azúcares", "4 g"], ["  Azúcares añadidos", "2 g"], ["Fibra dietética", "0 g"], ["Sodio", "320 mg"]
            ])
        case "IL":
            return Self("סימון תזונתי", .grid, [], ["סימון תזונתי", "ב־100 גרם"], [
                ["אנרגיה (קלוריות)", "250"], ["סך השומנים (גרם)", "10"], ["  חומצות שומן רוויות (גרם)", "2"],
                ["  חומצות שומן טראנס (גרם)", "פחות מ־0.5"], ["  כולסטרול (מ״ג)", "15"], ["נתרן (מ״ג)", "320"],
                ["סך הפחמימות (גרם)", "30"], ["  סוכרים (גרם)", "4"], ["  כפיות סוכר", "1"], ["חלבונים (גרם)", "10"]
            ], rtl: true)
        case "SA","AE","OM","KW","QA","BH":
            return Self("الحقائق التغذوية", .heavy, ["حصتان في العبوة", "حجم الحصة ١٠٠ غرام", "السعرات الحرارية   ٢٥٠"],
                        ["الكمية لكل حصة", "٪ القيمة اليومية"], [
                ["الدهون الكلية ١٠ غ", "١٣٪"], ["  الدهون المشبعة ٢ غ", "١٠٪"], ["  الدهون المتحولة ٠ غ", ""],
                ["الكوليسترول ١٥ ملغ", "٥٪"], ["الصوديوم ٣٢٠ ملغ", "١٤٪"], ["الكربوهيدرات الكلية ٣٠ غ", "١١٪"],
                ["  الألياف الغذائية ٠ غ", "٠٪"], ["  السكريات الكلية ٤ غ", ""], ["البروتين ١٠ غ", "٢٠٪"]
            ], rtl: true)
        case "RU":
            return Self("Пищевая ценность", .plain, ["в 100 г продукта"], [], [
                ["Белки", "10 г"], ["Жиры", "10 г"], ["Углеводы", "30 г"],
                ["Энергетическая ценность", "1050 кДж"], ["Калорийность", "250 ккал"]
            ])
        case "UA":
            return Self("Поживна цінність", .grid, [], ["Середні значення", "на 100 г"], [
                ["Енергетична цінність", "695 кДж / 164 ккал"], ["Жири", "0,4 г"], ["  з них насичені", "0,1 г"],
                ["Вуглеводи", "30 г"], ["  з них цукри", "4 г"], ["Білки", "10 г"], ["Сіль", "0,8 г"]
            ])
        default:
            return european(example)
        }
    }

    // Local supermarket back-of-pack tables follow the same row order, with
    // local headings, energy notation and nested fat and sugar rows.
    private static func european(_ example: NutritionExample) -> Self {
        let names: [String]
        let market: String
        if example.region == "CH" {
            market = example.language == "fr" ? "FR" : (example.language == "it" ? "IT" : "DE")
        } else {
            market = example.region
        }
        switch market {
        case "BG": names = ["Хранителна стойност","за 100 g","Енергийна стойност","Мазнини","от които наситени мастни киселини","Въглехидрати","от които захари","Белтъци","Сол"]
        case "EE": names = ["Toitumisalane teave","100 g kohta","Energiasisaldus","Rasvad","millest küllastunud rasvhapped","Süsivesikud","millest suhkrud","Valgud","Sool"]
        case "LV": names = ["Uzturvērtība","100 g","Enerģētiskā vērtība","Tauki","tostarp piesātinātās taukskābes","Ogļhidrāti","tostarp cukuri","Olbaltumvielas","Sāls"]
        case "LT": names = ["Maistingumas","100 g","Energinė vertė","Riebalai","iš kurių sočiųjų riebalų rūgščių","Angliavandeniai","iš kurių cukrų","Baltymai","Druska"]
        case "ES" where example.language == "ca":
            names = ["Informació nutricional","Per 100 g","Valor energètic","Greixos","dels quals saturats","Hidrats de carboni","dels quals sucres","Proteïnes","Sal"]
        case "ES": names = ["Información nutricional","Por 100 g","Valor energético","Grasas","de las cuales saturadas","Hidratos de carbono","de los cuales azúcares","Proteínas","Sal"]
        case "DE","AT",
             "BE" where example.language == "de":
            names = ["Durchschnittliche Nährwerte","je 100 g","Brennwert","Fett","davon gesättigte Fettsäuren","Kohlenhydrate","davon Zucker","Eiweiß","Salz"]
        case "NL",
             "BE" where example.language == "nl":
            names = ["Voedingswaarde","per 100 g","Energie","Vetten","waarvan verzadigd","Koolhydraten","waarvan suikers","Eiwitten","Zout"]
        case "FR","BE","LU": names = ["Valeurs nutritionnelles moyennes","pour 100 g","Énergie","Matières grasses","dont acides gras saturés","Glucides","dont sucres","Protéines","Sel"]
        case "IT": names = ["Dichiarazione nutrizionale","per 100 g","Energia","Grassi","di cui acidi grassi saturi","Carboidrati","di cui zuccheri","Proteine","Sale"]
        case "PT": names = ["Declaração nutricional","por 100 g","Energia","Lípidos","dos quais saturados","Hidratos de carbono","dos quais açúcares","Proteínas","Sal"]
        case "NO": names = ["Næringsinnhold","per 100 g","Energi","Fett","hvorav mettede fettsyrer","Karbohydrat","hvorav sukkerarter","Protein","Salt"]
        case "SE",
             "FI" where example.language == "sv":
            names = ["Näringsvärde","per 100 g","Energi","Fett","varav mättat fett","Kolhydrat","varav sockerarter","Protein","Salt"]
        case "FI": names = ["Ravintosisältö","100 g","Energia","Rasva","josta tyydyttynyttä","Hiilihydraatit","josta sokereita","Proteiini","Suola"]
        case "DK": names = ["Næringsindhold","pr. 100 g","Energi","Fedt","heraf mættede fedtsyrer","Kulhydrat","heraf sukkerarter","Protein","Salt"]
        case "CZ": names = ["Výživové údaje","na 100 g","Energetická hodnota","Tuky","z toho nasycené mastné kyseliny","Sacharidy","z toho cukry","Bílkoviny","Sůl"]
        case "SK": names = ["Výživové údaje","na 100 g","Energia","Tuky","z toho nasýtené mastné kyseliny","Sacharidy","z toho cukry","Bielkoviny","Soľ"]
        case "SI": names = ["Hranilna vrednost","na 100 g","Energijska vrednost","Maščobe","od tega nasičene maščobe","Ogljikovi hidrati","od tega sladkorji","Beljakovine","Sol"]
        case "HR": names = ["Hranjive vrijednosti","na 100 g","Energija","Masti","od kojih zasićene masne kiseline","Ugljikohidrati","od kojih šećeri","Bjelančevine","Sol"]
        case "HU": names = ["Átlagos tápérték","100 g-ban","Energia","Zsír","amelyből telített zsírsavak","Szénhidrát","amelyből cukrok","Fehérje","Só"]
        case "PL": names = ["Wartość odżywcza","w 100 g","Wartość energetyczna","Tłuszcz","w tym kwasy tłuszczowe nasycone","Węglowodany","w tym cukry","Białko","Sól"]
        case "RO": names = ["Declarație nutrițională","per 100 g","Valoare energetică","Grăsimi","din care acizi grași saturați","Glucide","din care zaharuri","Proteine","Sare"]
        case "GR","CY": names = ["Διατροφική δήλωση","ανά 100 g","Ενέργεια","Λιπαρά","εκ των οποίων κορεσμένα","Υδατάνθρακες","εκ των οποίων σάκχαρα","Πρωτεΐνες","Αλάτι"]
        case "TR": names = ["Enerji ve Besin Öğeleri","100 g için","Enerji","Yağ","Doymuş yağ","Karbonhidrat","Şekerler","Protein","Tuz"]
        default: names = ["Nutrition information","Per 100 g","Energy","Fat","of which saturates","Carbohydrate","of which sugars","Protein","Salt"]
        }
        let decimalPoint = ["GB","IE","MT"].contains(example.region)
        return Self(names[0], .grid, [], ["", names[1]], [
            [names[2], "1050 kJ / 250 kcal"], [names[3], "10 g"], ["  " + names[4], "2 g"],
            [names[5], "30 g"], ["  " + names[6], "4 g"], [names[7], "10 g"], [names[8], decimalPoint ? "0.80 g" : "0,80 g"]
        ])
    }
}

struct PrintedPackage: View {
    let panel: PackagePanel

    private var dense: Bool { panel.rows.count >= 9 }
    private var heavy: Bool { [.heavy, .canada, .brazil].contains(panel.style) }
    private var titleSize: CGFloat { panel.style == .plain ? 26 : (heavy || panel.style == .dark ? 28 : 23) }
    private var rowSize: CGFloat {
        if panel.name == "ข้อมูลโภชนาการ" { return 13 }
        if panel.columns.last == "% RDA*" { return 14 }
        return panel.style == .plain ? 20 : (dense ? 15 : 18)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: panel.name)
                    .font(.system(size: titleSize, weight: heavy ? .black : .bold))
                    .frame(maxWidth: .infinity, alignment: panel.style == .brazil ? .center : .leading)
                ForEach(panel.subhead, id: \.self) { line in
                    let prominent = heavy && panel.style != .brazil && line == panel.subhead.last
                    Text(verbatim: line)
                        .font(.system(size: prominent ? 21 : (panel.style == .plain ? 18 : 14),
                                      weight: prominent ? .bold : .medium))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .foregroundStyle(panel.style == .dark ? .white : .black)
            .background(panel.style == .dark ? Color.black : Color.white)
            if panel.style != .plain {
                Rectangle().frame(height: heavy ? 6 : 1.6)
            }
            if !panel.columns.isEmpty {
                cells(panel.columns, header: true).frame(height: 24)
                Rectangle().frame(height: heavy ? 3 : 1.6)
            }
            ForEach(panel.rows.indices, id: \.self) { idx in
                cells(panel.rows[idx], header: false)
                if panel.style != .plain && idx < panel.rows.count - 1 {
                    Rectangle().frame(height: panel.style == .heavy && idx == 0 ? 3 : 0.75)
                }
            }
            if !panel.note.isEmpty {
                Rectangle().frame(height: heavy ? 5 : 1)
                Text(verbatim: panel.note).font(.system(size: 10.5))
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .padding(5)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.45)
        .foregroundStyle(.black)
        .overlay(Rectangle().strokeBorder(.black, lineWidth: 1.8))
        .padding(7)
        .background(.white)
        .environment(\.layoutDirection, panel.rtl ? .rightToLeft : .leftToRight)
    }

    private func cells(_ values: [String], header: Bool) -> some View {
        let ruled = panel.style == .grid || panel.style == .brazil
        let valueWidth: CGFloat = header && panel.style == .canada ? 140 :
            values.count == 3 ? (panel.style == .brazil ? 47 : 74) : (ruled ? 102 : 96)
        return HStack(spacing: 0) {
            Text(verbatim: values[0])
                .fontWeight(header || (heavy && !values[0].hasPrefix(" ")) ? .bold : .regular)
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(1..<values.count, id: \.self) { i in
                if ruled { Rectangle().frame(width: 0.8) }
                Text(verbatim: values[i])
                    .allowsTightening(true)
                    .frame(width: (i == 2 && panel.columns.last == "% RDA*" ? 48 : valueWidth) - 10, alignment: ruled ? .center : .trailing)
                    .padding(.horizontal, 5)
            }
        }
        .font(.system(size: header ? 14 : rowSize, weight: header ? .bold : .regular))
        .frame(maxHeight: .infinity)
    }
}

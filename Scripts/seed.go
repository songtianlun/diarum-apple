//go:build ignore

// Fills a Diarum server with a demo account ("demo", "demo@1234") for
// screenshots and UI tests:
//
//	go run Scripts/seed.go http://127.0.0.1:8090
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"log"
	"math"
	"math/rand"
	"mime/multipart"
	"net/http"
	"os"
	"time"
)

var server, token string

func call(method, path, contentType string, body io.Reader, out any) {
	req, err := http.NewRequest(method, server+"/api/v1/"+path, body)
	if err != nil {
		log.Fatal(err)
	}
	req.Header.Set("Content-Type", contentType)
	req.Header.Set("Authorization", "Bearer "+token)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		log.Fatal(err)
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(res.Body)
	if res.StatusCode != http.StatusOK {
		log.Fatalf("%s: %d %s", path, res.StatusCode, data)
	}
	if out != nil {
		if err := json.Unmarshal(data, out); err != nil {
			log.Fatal(err)
		}
	}
}

func post(path string, body, out any) {
	data, _ := json.Marshal(body)
	call(http.MethodPost, path, "application/json", bytes.NewReader(data), out)
}

type rgb [3]float64

func mix(a, b rgb, t float64) rgb {
	t = math.Max(0, math.Min(1, t))
	return rgb{a[0] + (b[0]-a[0])*t, a[1] + (b[1]-a[1])*t, a[2] + (b[2]-a[2])*t}
}

// landscape paints layered hills under a sky with a sun or moon.
func landscape(seed int64, top, bottom, sun, near rgb, stars bool, w, h int) []byte {
	random := rand.New(rand.NewSource(seed))
	const layers = 5
	var phase [layers][4]float64
	for i := range phase {
		for j := range phase[i] {
			phase[i][j] = random.Float64() * 2 * math.Pi
		}
	}
	sunX, sunY, sunR := (0.25+0.5*random.Float64())*float64(w), 0.36*float64(h), 0.055*float64(w)
	far := mix(bottom, near, 0.25)
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for x := 0; x < w; x++ {
		var ridge [layers]float64
		u := float64(x) / float64(w)
		for i := range ridge {
			f := float64(i)
			ridge[i] = float64(h) * (0.5 + 0.1*f - (0.07-0.007*f)*math.Sin(u*(3+f)*2+phase[i][0]) -
				0.03*math.Sin(u*11+phase[i][1]) - 0.008*math.Sin(u*37+phase[i][2]) - 0.003*math.Sin(u*90+phase[i][3]))
		}
		for y := 0; y < h; y++ {
			c := mix(top, bottom, float64(y)/float64(h)/0.6)
			d := math.Hypot(float64(x)-sunX, float64(y)-sunY)
			c = mix(c, sun, 0.55*math.Exp(-d/(sunR*3.2)))
			c = mix(c, mix(sun, rgb{255, 255, 255}, 0.4), (sunR-d)/3)
			for i := range ridge {
				if float64(y) > ridge[i] {
					depth := (float64(y) - ridge[i]) / float64(h)
					c = mix(mix(far, near, float64(i)/(layers-1)), bottom, 0.22-depth*1.4)
				}
			}
			grain := random.Float64()*5 - 2.5
			img.SetRGBA(x, y, color.RGBA{clamp(c[0] + grain), clamp(c[1] + grain), clamp(c[2] + grain), 255})
		}
	}
	if stars {
		for range 260 {
			x, y, v := random.Intn(w-1), random.Intn(h*2/5), uint8(150+random.Intn(105))
			img.SetRGBA(x, y, color.RGBA{v, v, v, 255})
			img.SetRGBA(x+1, y, color.RGBA{v, v, v, 255})
		}
	}
	var out bytes.Buffer
	_ = jpeg.Encode(&out, img, &jpeg.Options{Quality: 88})
	return out.Bytes()
}

func clamp(v float64) uint8 { return uint8(math.Max(0, math.Min(255, v))) }

func upload(name string, data []byte) string {
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	part, _ := form.CreateFormFile("file", name)
	_, _ = part.Write(data)
	_ = form.Close()
	var media struct{ ID, File string }
	call(http.MethodPost, "media", form.FormDataContentType(), &body, &media)
	return fmt.Sprintf(`<img src="/api/v1/files/media/%s/%s">`, media.ID, media.File)
}

func main() {
	server = os.Args[1]
	post("auth/register", map[string]string{"username": "demo", "email": "demo@example.com", "password": "demo@1234", "passwordConfirm": "demo@1234"}, nil)
	var session struct{ Token string }
	post("auth/login", map[string]string{"usernameOrEmail": "demo", "password": "demo@1234"}, &session)
	token = session.Token

	type scene struct {
		top, bottom, sun, near rgb
		stars                  bool
	}
	scenes := []scene{
		{rgb{58, 78, 130}, rgb{250, 180, 130}, rgb{255, 226, 170}, rgb{42, 32, 52}, false},    // dusk
		{rgb{110, 170, 220}, rgb{226, 240, 246}, rgb{255, 250, 225}, rgb{44, 92, 70}, false},  // morning
		{rgb{14, 20, 48}, rgb{70, 84, 134}, rgb{236, 236, 214}, rgb{8, 12, 28}, true},         // night
		{rgb{240, 150, 110}, rgb{255, 214, 160}, rgb{255, 240, 200}, rgb{108, 50, 52}, false}, // autumn
		{rgb{150, 180, 200}, rgb{236, 236, 238}, rgb{255, 255, 250}, rgb{80, 98, 122}, false}, // snow
		{rgb{80, 150, 160}, rgb{250, 226, 190}, rgb{255, 240, 200}, rgb{24, 72, 82}, false},   // sea
	}
	images := make([]string, 12)
	for i := range images {
		s := scenes[i%len(scenes)]
		w, h := 1440, 1080
		if i%4 == 3 {
			w, h = 1080, 1350
		}
		images[i] = upload(fmt.Sprintf("photo-%02d.jpg", i+1), landscape(int64(i+3), s.top, s.bottom, s.sun, s.near, s.stars, w, h))
	}

	task := func(done bool, text string) string {
		checked := ""
		if done {
			checked = ` checked="checked"`
		}
		return fmt.Sprintf(`<li data-checked="%v" data-type="taskItem"><label><input type="checkbox"%s><span></span></label><div><p>%s</p></div></li>`, done, checked, text)
	}
	showcase := "<p>清晨六点出发，山路上只有我们几个人。雾还没散，脚下的石阶湿漉漉的，空气里全是松针的味道。</p>" + images[0] +
		"<p>到山顶的时候，太阳<strong>刚好跳出云海</strong>。大家都没说话，就这么安静地看了很久。</p>" +
		`<ul data-type="taskList">` + task(true, "带保温杯和热可可") + task(true, "拍一张全家福") + task(false, "把照片洗出来寄给外婆") + "</ul>" +
		"<blockquote><p>会当凌绝顶，一览众山小。</p></blockquote>" +
		"<h2>路线记录</h2><ol><li><p>北门上山，约两小时</p></li><li><p>山顶停留四十分钟</p></li><li><p>沿溪谷下山，<mark>风景更好</mark></p></li></ol>"
	entries := []struct {
		ago                    int
		content, mood, weather string
	}{
		{1, showcase, "🥳", "☀️"},
		{2, "<p>整理了一下午书架，翻出大学时的笔记本，夹着一张旧电影票。突然很想给老朋友打个电话，于是就打了，聊了一个多小时。</p>", "😌", "⛅"},
		{3, "<p>下雨天，在窗边听了一整张唱片。</p><p>晚饭做了番茄牛腩，火候终于对了：小火两个半小时，最后十分钟再放番茄。</p>" + images[1], "😊", "🌧️"},
		{4, "<p>项目终于上线！和同事一起吃了火锅庆祝。</p><ul><li><p>首日没有严重问题</p></li><li><p>明天补文档</p></li></ul>", "💪", "☁️"},
		{6, "<p>傍晚去湖边散步，正好赶上日落。水面从金色变成粉色，再慢慢沉到蓝里去。</p>" + images[3] + images[5] + images[0] + images[7], "😊", "☀️"},
		{7, "<p>读完了《山茶文具店》。原来好好写一封信，是一件这么郑重的事。</p>", "🤔", "⛅"},
		{9, "<p>第一次带小朋友看星星，他问月亮为什么一直跟着我们走。</p>" + images[2] + images[8], "🥳", "☀️"},
		{10, "<p>跑了五公里，配速比上周快了二十秒。</p>", "💪", "☀️"},
		{12, "<p>初雪。整座城市都安静下来了。</p>" + images[4], "😌", "❄️"},
		{13, "<p>有点累，早睡。</p>", "😴", "☁️"},
		{15, "<p>和爸妈视频，他们在阳台种的草莓结果了。</p>", "😊", "☀️"},
		{17, "<p>去看了一个小型摄影展，最喜欢那组关于海的照片。</p>" + images[11] + images[5], "🤔", "⛅"},
		{20, "<p>把阳台收拾出来，摆了两把椅子。以后可以在这里喝咖啡了。</p>", "😌", "☀️"},
		{23, "<p>秋天最后的银杏。</p>" + images[9], "😊", "☀️"},
		{27, "<p>和老同学聚餐，大家都没怎么变。</p>", "🥳", "☁️"},
		{31, "<p>清晨的公园，几乎没有人。</p>" + images[6] + images[10], "😌", "🌫️"},
		{36, "<p>学会了做戚风蛋糕，第三次终于没有塌。</p>", "💪", "☀️"},
		{41, "<p>坐夜班火车回家，窗外一片漆黑，偶尔有灯。</p>" + images[2], "🤔", "☁️"},
	}
	now := time.Now()
	save := func(day time.Time, content, mood, weather string) {
		post("diaries/upsert", map[string]string{"date": day.Format("2006-01-02"), "content": content, "mood": mood, "weather": weather}, nil)
	}
	for _, e := range entries {
		save(now.AddDate(0, 0, -e.ago), e.content, e.mood, e.weather)
	}
	save(now.AddDate(-1, 0, 0), "<p>在海边等到了日出，风很大，但一切都值得。</p>"+images[5], "🥳", "☀️")
	save(now.AddDate(-3, 0, 0), "<p>搬进新家的第一晚，坐在地板上吃外卖，灯还没装好，点了蜡烛。</p>", "😊", "❄️")
	fmt.Printf("seeded %d entries and %d photos\n", len(entries)+2, len(images))
}

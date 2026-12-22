defmodule SosBharatWeb.SearchRealLifeTest do
  @moduledoc """
  How people in India really type into a search box: Hinglish in any spelling, Hindi and
  Gujarati script, typing mistakes, quantities, brand names used as the product, services by
  their everyday name, and extra words ("near me", "chahiye", "ki dukan").

  Add a line to `@finds` whenever a real search disappoints, then fix the search
  (words live in `priv/search_words.txt`).
  """
  use SosBharatWeb.ConnCase, async: true

  @here %{lat: 26.9124, lng: 75.7873}

  # {what they type, what must be among the first results}
  @finds [
    # milk
    {"doodh", "Amul Taaza Milk 500ml"},
    {"dudh", "Amul Taaza Milk 500ml"},
    {"dhoodh", "Amul Taaza Milk 500ml"},
    {"दूध", "Amul Taaza Milk 500ml"},
    {"દૂધ", "Amul Taaza Milk 500ml"},
    {"doodh chahiye", "Amul Taaza Milk 500ml"},
    {"amul doodh", "Amul Taaza Milk 500ml"},
    {"amul dudh 500 ml", "Amul Taaza Milk 500ml"},
    {"amull milk", "Amul Taaza Milk 500ml"},
    {"milk packet near me", "Amul Taaza Milk 500ml"},
    {"दूध चाहिए", "Amul Taaza Milk 500ml"},
    {"mujhe doodh chahiye", "Amul Taaza Milk 500ml"},
    # atta, rice, dal
    {"atta 5kg", "Aashirvaad Atta 5kg"},
    {"5 kg aata", "Aashirvaad Atta 5kg"},
    {"5kg atta price", "Aashirvaad Atta 5kg"},
    {"atta 10 kg", "Aashirvaad Atta 5kg"},
    {"ashirvad atta", "Aashirvaad Atta 5kg"},
    {"ashirwad aata", "Aashirvaad Atta 5kg"},
    {"gehu ka aata", "Aashirvaad Atta 5kg"},
    {"आटा ५ किलो", "Aashirvaad Atta 5kg"},
    {"ઘઉંનો લોટ", "Aashirvaad Atta 5kg"},
    {"chawal", "India Gate Basmati Rice 1kg"},
    {"chaawal", "India Gate Basmati Rice 1kg"},
    {"chaval 1 kilo", "India Gate Basmati Rice 1kg"},
    {"basmati chawal", "India Gate Basmati Rice 1kg"},
    {"basmti rice", "India Gate Basmati Rice 1kg"},
    {"ચોખા", "India Gate Basmati Rice 1kg"},
    {"arhar dal", "Toor Dal 1kg"},
    {"tuvar daal", "Toor Dal 1kg"},
    {"तूर दाल", "Toor Dal 1kg"},
    # other groceries
    {"paneer", "Fresh Paneer 200g"},
    {"panir", "Fresh Paneer 200g"},
    {"pneer", "Fresh Paneer 200g"},
    {"पनीर", "Fresh Paneer 200g"},
    {"dahi", "Mother Dairy Curd 400g"},
    {"chini", "Sugar 1kg"},
    {"cheeni 1kg", "Sugar 1kg"},
    {"shakkar", "Sugar 1kg"},
    {"namak", "Tata Salt 1kg"},
    {"tata namak", "Tata Salt 1kg"},
    {"tel", "Fortune Sunflower Oil 1L"},
    {"khane ka tel", "Fortune Sunflower Oil 1L"},
    {"sarso tel", "Mustard Oil 1 litre"},
    {"sarson ka tel", "Mustard Oil 1 litre"},
    {"ande", "Farm Eggs (6 pcs)"},
    {"anda tray", "Farm Eggs (6 pcs)"},
    {"egg", "Farm Eggs (6 pcs)"},
    {"chai patti", "Tata Tea Gold 250g"},
    {"chaipatti", "Tata Tea Gold 250g"},
    {"चाय पत्ती", "Tata Tea Gold 250g"},
    {"biskut", "Parle-G Biscuit"},
    {"parle g", "Parle-G Biscuit"},
    {"parleg", "Parle-G Biscuit"},
    {"parle ji biscuit", "Parle-G Biscuit"},
    {"magi", "Maggi Noodles"},
    {"maggie", "Maggi Noodles"},
    {"मैगी", "Maggi Noodles"},
    {"lays", "Lay's Classic Chips"},
    {"chips", "Lay's Classic Chips"},
    {"besan", "Gram Flour 500g"},
    {"haldi", "Everest Turmeric Powder"},
    {"mirchi powder", "Red Chilli Powder"},
    {"garam masala", "Everest Garam Masala"},
    {"garm masla", "Everest Garam Masala"},
    {"cold drink", "Thums Up 750ml"},
    {"coldrink", "Thums Up 750ml"},
    {"thanda", "Thums Up 750ml"},
    {"pani ki bottle", "Bisleri Water 1L"},
    {"bislery", "Bisleri Water 1L"},
    {"colget", "Colgate Strong Teeth"},
    {"toothpaste", "Colgate Strong Teeth"},
    {"tooth paste", "Colgate Strong Teeth"},
    {"sabun", "Lifebuoy Soap"},
    {"nahane ka sabun", "Lifebuoy Soap"},
    {"surf", "Surf Excel 1kg"},
    {"kapde dhone ka powder", "Surf Excel 1kg"},
    {"washing powder", "Surf Excel 1kg"},
    {"shampu", "Head & Shoulders Shampoo"},
    {"head and shoulder", "Head & Shoulders Shampoo"},
    {"sanitary pad", "Whisper Ultra Pads"},
    {"diaper", "Pampers Baby Pants"},
    {"daiper", "Pampers Baby Pants"},
    # vegetables and fruit
    {"pyaj", "Onion 1kg"},
    {"pyaaz", "Onion 1kg"},
    {"कांदा", "Onion 1kg"},
    {"ડુંગળી", "Onion 1kg"},
    {"aalu", "Potato 1kg"},
    {"allu", "Potato 1kg"},
    {"tamater", "Tomato 1kg"},
    {"टमाटर", "Tomato 1kg"},
    {"kela", "Banana (dozen)"},
    {"केले", "Banana (dozen)"},
    {"sabji wala", "Taaza Sabzi Bhandar"},
    {"sabzi ki dukan", "Taaza Sabzi Bhandar"},
    {"vegetable shop near me", "Taaza Sabzi Bhandar"},
    # medicine
    {"medical", "Ravi Medicos"},
    {"medical near me", "Ravi Medicos"},
    {"medical store", "Ravi Medicos"},
    {"dawai ki dukan", "Ravi Medicos"},
    {"chemist shop", "Ravi Medicos"},
    {"pharmacy", "Ravi Medicos"},
    {"दवाई की दुकान", "Ravi Medicos"},
    {"दवा", "Ravi Medicos"},
    {"દવાની દુકાન", "Ravi Medicos"},
    {"bukhar ki dawa", "Paracetamol 650 (Dolo)"},
    {"dolo 650", "Paracetamol 650 (Dolo)"},
    {"crocin", "Paracetamol 650 (Dolo)"},
    {"sar dard ki goli", "Paracetamol 650 (Dolo)"},
    # shops by everyday name
    {"kirana", "Sharma General Store"},
    {"kirane ki dukan", "Sharma General Store"},
    {"किराना स्टोर", "Sharma General Store"},
    {"kiryana store", "Sharma General Store"},
    {"parchun ki dukan", "Sharma General Store"},
    {"ration", "Sharma General Store"},
    {"sharma ji ki dukan", "Sharma General Store"},
    {"शर्मा जनरल स्टोर", "Sharma General Store"},
    {"mithai", "Laxmi Sweets"},
    {"mithai ki dukan", "Laxmi Sweets"},
    {"laxmi mithai", "Laxmi Sweets"},
    {"lakshmi sweets", "Laxmi Sweets"},
    {"birthday cake", "Eggless Cake 500g"},
    {"kek", "Eggless Cake 500g"},
    {"nai ki dukan", "Royal Hair Salon"},
    {"saloon", "Royal Hair Salon"},
    {"baal katwana", "Royal Hair Salon"},
    {"beauty parlor", "Royal Hair Salon"},
    # services
    {"bijli wala", "Ramesh Electrician"},
    {"bijli ka kaam", "Ramesh Electrician"},
    {"electrition", "Ramesh Electrician"},
    {"बिजली वाला", "Ramesh Electrician"},
    {"nal wala", "Plumber for home"},
    {"plamber", "Plumber for home"},
    {"nal thik karne wala", "Plumber for home"},
    {"ac reparing", "AC Repair and Service"},
    {"a.c. repair", "AC Repair and Service"},
    {"ac service near me", "AC Repair and Service"},
    {"mobile recharge", "Mobile Recharge and Bill Payment"},
    {"moblie recharge", "Mobile Recharge and Bill Payment"},
    {"darji", "Pinky Ladies Tailor"},
    {"silai", "Pinky Ladies Tailor"},
    {"blouse silai", "Pinky Ladies Tailor"},
    {"joote", "Kids School Shoes"},
    {"school ke jute", "Kids School Shoes"},
    {"जूते", "Kids School Shoes"},
    {"tshirt", "Cotton T-Shirt"},
    {"t shirt", "Cotton T-Shirt"},
    {"sadi", "Banarasi Saree"},
    {"saari", "Banarasi Saree"},
    {"साड़ी", "Banarasi Saree"},
    {"copy kitab", "Classmate Notebook"},
    {"charger", "Fast Mobile Charger"},
    {"mobile ka charger", "Fast Mobile Charger"},
    {"gas cylinder", "LPG Cylinder Refill"},
    {"gais silendar", "LPG Cylinder Refill"},
    # neighbours' posts
    {"maid chahiye", "House help available for cooking and cleaning"},
    {"kaam wali bai", "House help available for cooking and cleaning"},
    {"kamwali", "House help available for cooking and cleaning"},
    {"room on rent", "1 BHK flat for rent"},
    {"kiraye ka kamra", "1 BHK flat for rent"},
    {"kiraye pe makan", "1 BHK flat for rent"},
    {"old cycle", "Second hand bicycle for sale"},
    {"purani cycle", "Second hand bicycle for sale"},
    {"driver ki naukri", "Driver job, full time"},
    {"driver job", "Driver job, full time"},
    {"tuition", "Home tutor for class 6 to 10"},
    {"tution teacher", "Home tutor for class 6 to 10"}
  ]

  # A second set, written after the search was built and not tuned for one by one.
  @more [
    {"dudh ka packet", "Amul Taaza Milk 500ml"},
    {"half litre milk", "Amul Taaza Milk 500ml"},
    {"amul ka doodh kitne ka hai", "Amul Taaza Milk 500ml"},
    {"aashirwad atta 5 kilo", "Aashirvaad Atta 5kg"},
    {"gehun", "Aashirvaad Atta 5kg"},
    {"attta", "Aashirvaad Atta 5kg"},
    {"basmati chaval 1kg price", "India Gate Basmati Rice 1kg"},
    {"indiagate rice", "India Gate Basmati Rice 1kg"},
    {"बासमती चावल", "India Gate Basmati Rice 1kg"},
    {"peeli dal", "Toor Dal 1kg"},
    {"dahii", "Mother Dairy Curd 400g"},
    {"mother dairy dahi", "Mother Dairy Curd 400g"},
    {"suger", "Sugar 1kg"},
    {"sugr", "Sugar 1kg"},
    {"tata salt 1 kg", "Tata Salt 1kg"},
    {"namk", "Tata Salt 1kg"},
    {"fortune tel", "Fortune Sunflower Oil 1L"},
    {"sunflower tel", "Fortune Sunflower Oil 1L"},
    {"surajmukhi tel", "Fortune Sunflower Oil 1L"},
    {"kacchi ghani tel", "Mustard Oil 1 litre"},
    {"anday", "Farm Eggs (6 pcs)"},
    {"eggs 6", "Farm Eggs (6 pcs)"},
    {"tata chai", "Tata Tea Gold 250g"},
    {"chay patti", "Tata Tea Gold 250g"},
    {"parle biscut", "Parle-G Biscuit"},
    {"bisket", "Parle-G Biscuit"},
    {"nudels", "Maggi Noodles"},
    {"maggi packet", "Maggi Noodles"},
    {"aloo chips", "Lay's Classic Chips"},
    {"haldi powder", "Everest Turmeric Powder"},
    {"everest haldi", "Everest Turmeric Powder"},
    {"lal mirch powder", "Red Chilli Powder"},
    {"lal mirchi", "Red Chilli Powder"},
    {"thumbs up", "Thums Up 750ml"},
    {"thumsup", "Thums Up 750ml"},
    {"bisleri bottle", "Bisleri Water 1L"},
    {"peene ka pani", "Bisleri Water 1L"},
    {"colgate paste", "Colgate Strong Teeth"},
    {"kolget", "Colgate Strong Teeth"},
    {"lifeboy sabun", "Lifebuoy Soap"},
    {"surf exel", "Surf Excel 1kg"},
    {"kapde dhone ka sabun", "Surf Excel 1kg"},
    {"baal dhone ka shampoo", "Head & Shoulders Shampoo"},
    {"whisper", "Whisper Ultra Pads"},
    {"bachhe ka diaper", "Pampers Baby Pants"},
    {"1 kilo pyaz", "Onion 1kg"},
    {"pyaaj tamatar", "Onion 1kg"},
    {"aaloo", "Potato 1kg"},
    {"tamatar 1kg", "Tomato 1kg"},
    {"tamato", "Tomato 1kg"},
    {"1 darjan kela", "Banana (dozen)"},
    {"taji sabji", "Taaza Sabzi Bhandar"},
    {"sabjiwala", "Taaza Sabzi Bhandar"},
    {"madical store", "Ravi Medicos"},
    {"medicle", "Ravi Medicos"},
    {"medisin", "Ravi Medicos"},
    {"davai", "Ravi Medicos"},
    {"24 hour medical", "Ravi Medicos"},
    {"nearest pharmacy", "Ravi Medicos"},
    {"ravi medical", "Ravi Medicos"},
    {"रवि मेडिकल", "Ravi Medicos"},
    {"દવા", "Ravi Medicos"},
    {"paracitamol", "Paracetamol 650 (Dolo)"},
    {"fever tablet", "Paracetamol 650 (Dolo)"},
    {"kirana dukaan pass me", "Sharma General Store"},
    {"grocery store near me", "Sharma General Store"},
    {"sharma store", "Sharma General Store"},
    {"parchuni", "Sharma General Store"},
    {"કરિયાણાની દુકાન", "Sharma General Store"},
    {"meethai", "Laxmi Sweets"},
    {"kaju katli", "Kaju Katli 500g"},
    {"kaju barfi", "Kaju Katli 500g"},
    {"cake order", "Eggless Cake 500g"},
    {"janamdin cake", "Eggless Cake 500g"},
    {"barbar shop", "Royal Hair Salon"},
    {"hair cutting", "Royal Hair Salon"},
    {"salon for men", "Royal Hair Salon"},
    {"bijlee wala", "Ramesh Electrician"},
    {"elektrician", "Ramesh Electrician"},
    {"light theek karne wala", "Ramesh Electrician"},
    {"wiring", "Ramesh Electrician"},
    {"nal repair", "Plumber for home"},
    {"plumbar", "Plumber for home"},
    {"pipe leakage", "Plumber for home"},
    {"ac thik karna hai", "AC Repair and Service"},
    {"ac mistri", "AC Repair and Service"},
    {"mobile richarge", "Mobile Recharge and Bill Payment"},
    {"jio recharge", "Mobile Recharge and Bill Payment"},
    {"bijli bill", "Mobile Recharge and Bill Payment"},
    {"ladies tailer", "Pinky Ladies Tailor"},
    {"suit silai", "Pinky Ladies Tailor"},
    {"bachon ke joote", "Kids School Shoes"},
    {"school shoes", "Kids School Shoes"},
    {"sports shoes", "Kids School Shoes"},
    {"tee shirt", "Cotton T-Shirt"},
    {"banarsi sari", "Banarasi Saree"},
    {"school copy", "Classmate Notebook"},
    {"type c charger", "Fast Mobile Charger"},
    {"phone charger", "Fast Mobile Charger"},
    {"gas silinder", "LPG Cylinder Refill"},
    {"gas ki tanki", "LPG Cylinder Refill"},
    {"t.v.", "Television 32 inch"},
    {"tv 32 inch", "Television 32 inch"},
    {"kursi", "Plastic Chair"},
    {"balti", "Metal Bucket"},
    {"ghar ka kaam karne wali", "House help available for cooking and cleaning"},
    {"khana banane wali bai", "House help available for cooking and cleaning"},
    {"safai wali", "House help available for cooking and cleaning"},
    {"room for rent", "1 BHK flat for rent"},
    {"1bhk", "1 BHK flat for rent"},
    {"1 bhk flat", "1 BHK flat for rent"},
    {"kiraye ka ghar", "1 BHK flat for rent"},
    {"second hand cycle", "Second hand bicycle for sale"},
    {"sycle", "Second hand bicycle for sale"},
    {"driver", "Driver job, full time"},
    {"driver chahiye", "Driver job, full time"},
    {"job", "Driver job, full time"},
    {"home tution", "Home tutor for class 6 to 10"},
    {"class 10 tuition", "Home tutor for class 6 to 10"},
    {"bachon ko padhane wala", "Home tutor for class 6 to 10"}
  ]

  # {what they type, what must NOT come up}
  @avoids [
    {"tel", "Television 32 inch"},
    {"rice", "Price list register"},
    {"doodh", "Aashirvaad Atta 5kg"},
    {"atta", "Amul Taaza Milk 500ml"},
    {"chai", "Plastic Chair"},
    {"namak", "Nameplate for door"},
    {"medical near me", "Metal Bucket"},
    {"doodh chahiye", "Plastic Chair"},
    {"xyzzy", "Amul Taaza Milk 500ml"},
    {"dawai ki dukan", "Laxmi Sweets"}
  ]

  setup do
    kirana = shop(user(), 0.002, 0.0, %{name: "Sharma General Store"})

    for title <- [
          "Amul Taaza Milk 500ml",
          "Aashirvaad Atta 5kg",
          "India Gate Basmati Rice 1kg",
          "Toor Dal 1kg",
          "Fresh Paneer 200g",
          "Mother Dairy Curd 400g",
          "Sugar 1kg",
          "Tata Salt 1kg",
          "Fortune Sunflower Oil 1L",
          "Mustard Oil 1 litre",
          "Farm Eggs (6 pcs)",
          "Tata Tea Gold 250g",
          "Parle-G Biscuit",
          "Maggi Noodles",
          "Lay's Classic Chips",
          "Gram Flour 500g",
          "Everest Turmeric Powder",
          "Red Chilli Powder",
          "Everest Garam Masala",
          "Thums Up 750ml",
          "Bisleri Water 1L",
          "Colgate Strong Teeth",
          "Lifebuoy Soap",
          "Surf Excel 1kg",
          "Head & Shoulders Shampoo",
          "Whisper Ultra Pads",
          "Pampers Baby Pants",
          "Plastic Chair",
          "Metal Bucket",
          "Nameplate for door",
          "Price list register",
          "Classmate Notebook"
        ],
        do: item(kirana, title)

    sabzi = shop(user(), 0.003, 0.0, %{name: "Taaza Sabzi Bhandar"})
    for t <- ["Onion 1kg", "Potato 1kg", "Tomato 1kg", "Banana (dozen)"], do: item(sabzi, t)

    medicos = shop(user(), 0.004, 0.0, %{name: "Ravi Medicos", category: "medical_stores"})
    item(medicos, "Paracetamol 650 (Dolo)")

    sweets = shop(user(), 0.005, 0.0, %{name: "Laxmi Sweets", category: "desserts"})
    item(sweets, "Kaju Katli 500g")
    item(sweets, "Eggless Cake 500g")

    shop(user(), 0.006, 0.0, %{name: "Royal Hair Salon", category: "beauty"})
    shop(user(), 0.006, 0.0, %{name: "Ramesh Electrician", category: "home_services"})
    shop(user(), 0.007, 0.0, %{name: "Pinky Ladies Tailor", category: "fashion"})

    fashion = shop(user(), 0.007, 0.0, %{name: "City Fashion", category: "fashion"})
    for t <- ["Kids School Shoes", "Cotton T-Shirt", "Banarasi Saree"], do: item(fashion, t)

    mobile = shop(user(), 0.008, 0.0, %{name: "Om Mobile Point", category: "electronics"})

    for t <- [
          "Fast Mobile Charger",
          "Mobile Recharge and Bill Payment",
          "Television 32 inch",
          "LPG Cylinder Refill"
        ],
        do: item(mobile, t)

    for {kind, title} <- [
          {"business", "Plumber for home"},
          {"business", "AC Repair and Service"},
          {"job", "Driver job, full time"},
          {"business", "Home tutor for class 6 to 10"},
          {"business", "House help available for cooking and cleaning"},
          {"classified", "1 BHK flat for rent"},
          {"classified", "Second hand bicycle for sale"}
        ],
        do: post_row(user(), 0.002, %{kind: kind, title: title})

    :ok
  end

  defp titles(conn, q, extra \\ %{}) do
    conn
    |> get(~p"/api/v1/search/nearby", @here |> Map.put(:q, q) |> Map.merge(extra))
    |> json_response(200)
    |> Map.fetch!("data")
    |> Enum.map(fn
      %{"type" => "item", "item" => i} -> i["title"]
      %{"type" => "shop", "shop" => s} -> s["name"]
      %{"type" => "post", "post" => p} -> p["title"]
    end)
  end

  test "finds what people mean, near the top", %{conn: conn} do
    missed =
      for {q, want} <- @finds ++ @more, got = titles(conn, q), want not in Enum.take(got, 5) do
        "#{q} → wanted #{want}, got #{inspect(Enum.take(got, 6))}"
      end

    assert missed == [],
           "#{length(missed)} of #{length(@finds ++ @more)}:\n" <> Enum.join(missed, "\n")
  end

  test "the word list has each word once" do
    words =
      "priv/search_words.txt"
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.reject(&String.starts_with?(&1, "#"))
      |> Enum.flat_map(&String.split(&1, [":", ","]))
      |> Enum.map(&SosBharat.Search.Words.normalize/1)

    assert "" not in words
    assert words -- Enum.uniq(words) == []
  end

  test "the database and the server normalise text the same way" do
    for text <- [
          "Lay's  Classic (5kg)",
          "A.C. Repair & Service!!",
          "साड़ी ज़रा चाँदी ५किलो",
          "ઘઉંનો લોટ ૧૦kg।",
          "₹50 T-Shirt/Kurta_XL",
          "head&shoulders 7up 1.5L",
          "Café’s — “best”"
        ] do
      %{rows: [[sql]]} = SosBharat.Repo.query!("SELECT sb_norm($1)", [text])
      assert sql == SosBharat.Search.Words.normalize(text)
    end
  end

  test "one odd word does not empty the page, and the app is told", %{conn: conn} do
    get = fn q ->
      conn |> get(~p"/api/v1/search/nearby", Map.put(@here, :q, q)) |> json_response(200)
    end

    assert %{"matched" => "all"} = get.("amul doodh")
    assert %{"matched" => "some", "data" => [%{"item" => i} | _]} = get.("gokul doodh")
    assert i["title"] == "Amul Taaza Milk 500ml"
    assert %{"matched" => "some", "data" => []} = get.("xyzzy")
  end

  test "looks further away when nothing near has it, and pages stay there", %{conn: conn} do
    far = shop(user(), 0.12, 0.0, %{name: "Far Shop"})
    for n <- 1..3, do: item(far, "Trombone #{n}")

    params = Map.merge(@here, %{q: "trombone", limit: 2})
    first = conn |> get(~p"/api/v1/search/nearby", params) |> json_response(200)
    assert length(first["data"]) == 2
    assert hd(first["data"])["distance_m"] > 10_000

    next = Map.put(params, :cursor, first["next_cursor"])
    second = conn |> get(~p"/api/v1/search/nearby", next) |> json_response(200)
    assert [_] = second["data"]
    assert second["next_cursor"] == nil

    # A radius the caller chose is kept.
    assert titles(conn, "trombone", %{radius_m: 5000}) == []
  end

  test "minors do not see jobs", %{conn: conn} do
    teen = user(%{age_group: "girl_13_18"})
    assert "Driver job, full time" in titles(conn, "driver job")
    refute "Driver job, full time" in titles(auth(conn, teen), "driver job")
  end

  test "typeahead understands half-typed Hinglish", %{conn: conn} do
    for {q, want} <- [
          {"doo", "Amul Taaza Milk 500ml"},
          {"चाव", "India Gate Basmati Rice 1kg"},
          {"sabu", "Lifebuoy Soap"},
          {"amul do", "Amul Taaza Milk 500ml"},
          {"daw", "Ravi Medicos"}
        ] do
      body =
        conn |> get(~p"/api/v1/search/suggest", Map.put(@here, :q, q)) |> json_response(200)

      assert want in Enum.map(body["data"], & &1["text"]), "#{q} should suggest #{want}"
    end
  end

  test "the community feed's search understands the same words", %{conn: conn} do
    body =
      conn
      |> auth(user())
      |> get(~p"/api/v1/posts/feed", Map.put(@here, :q, "kaam wali chahiye"))
      |> json_response(200)

    assert "House help available for cooking and cleaning" in Enum.map(
             body["data"],
             & &1["title"]
           )
  end

  test "does not bring unrelated things", %{conn: conn} do
    wrong = for {q, bad} <- @avoids, bad in titles(conn, q), do: "#{q} → #{bad}"
    assert wrong == []
  end
end

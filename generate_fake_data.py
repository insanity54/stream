import csv
import sys
from faker import Faker

def main():
    if len(sys.argv) > 1:
        try:
            n = int(sys.argv[1])
        except ValueError:
            print("Usage: python generate_fake_data.py [num_records] [output_file]")
            sys.exit(1)
    else:
        n = 100

    if len(sys.argv) > 2:
        output_file = sys.argv[2]
    else:
        output_file = 'fake_data.csv'

    fake = Faker()
    fields = ['name', 'address', 'email', 'phone_number', 'job', 'company', 'date_of_birth']

    with open(output_file, 'w', newline='') as csvfile:
        writer = csv.DictWriter(csvfile, fieldnames=fields)
        writer.writeheader()
        for _ in range(n):
            row = {
                'name': fake.name(),
                'address': fake.address().replace('\n', ', '),
                'email': fake.email(),
                'phone_number': fake.phone_number(),
                'job': fake.job(),
                'company': fake.company(),
                'date_of_birth': fake.date_of_birth(minimum_age=18, maximum_age=80).isoformat()
            }
            writer.writerow(row)

    print(f"Generated {n} records to {output_file}")

if __name__ == "__main__":
    main()
